# frozen_string_literal: true

require_relative "errors"
require_relative "workflow_chain"

module Giraffe
  # An observer needs the same identity and revision checks as a writer,
  # without opening a mirror or requiring the original repository to exist.
  module RunState
    def self.latest(rows, id: nil)
      verify_rows!(rows, id: id)
      latest_revision(rows)
    end

    # The revision 1 state frozen at run start.
    def self.initial(rows, id: nil)
      verify_rows!(rows, id: id)
      rows.min_by { |row| row.fetch("revision") }
    end

    def self.verify_rows!(rows, id:)
      raise Error, "local state journal is empty" if rows.empty?
      expected = id || rows.first.fetch("run_id")
      raise Error, "harness state identity mismatch" unless rows.all? { |r| r["version"] == 1 && r["run_id"] == expected }
      verify_workflow!(rows)
    end

    # Replaying the linked revision chain rejects forks, gaps, rewrites and other runs.
    def self.verify_workflow!(rows) = workflow_chain(rows)

    # The snapshot that was in force when the journal row at +position+ was written.
    def self.workflow_at(rows, position:)
      raise Error, "no journal row at that position" unless position.is_a?(Integer) && position >= 0 && position < rows.size
      workflow_chain(rows.first(position + 1)).last.fetch("snapshot")
    end

    def self.workflow_chain(rows) = WorkflowChain.build(rows)

    # Reconstructs and validates the state journal rows to write on restore.
    def self.restore_rows(state)
      chain = state.dig("runtime", "sync_checkpoint", "workflow_chain")
      rows = chain.is_a?(Array) && chain.size > 1 ? chain_rows(state, chain: chain) : [state]
      latest(rows, id: state.fetch("run_id"))
      rows
    end

    def self.chain_rows(state, chain:)
      raise Error, "invalid checkpoint workflow chain" unless state.fetch("revision") >= chain.size
      earlier = chain[0...-1].each_with_index.map { |entry, i| restored_step(state, entry: entry, revision: i + 1) }
      earlier + [state.merge("workflow_revision" => chain.last["revision"])]
    end

    def self.restored_step(state, entry:, revision:)
      base = state.except("workflow_revision").merge("revision" => revision, "config" => state["config"].merge("workflow_snapshot" => entry["snapshot"]))
      entry["revision"] ? base.merge("workflow_revision" => entry["revision"]) : base
    end

    # Continues from the workflow revision in force so a harness save never overwrites a live edit.
    def self.next_row(proposed, rows:, run_id:, current_workflow:)
      return proposed.merge("revision" => proposed.fetch("revision") + 1) if rows.empty?
      latest = latest(rows, id: run_id)
      adopt_workflow_edit(proposed, latest: latest, current_workflow: current_workflow).merge("revision" => latest.fetch("revision") + 1)
    end

    def self.adopt_workflow_edit(proposed, latest:, current_workflow:)
      snapshot = latest.dig("config", "workflow_snapshot")
      stale = proposed.dig("config", "workflow_snapshot") == current_workflow
      row = snapshot && stale ? proposed.merge("config" => proposed["config"].merge("workflow_snapshot" => snapshot)) : proposed
      return row unless stale
      latest["workflow_revision"] ? row.merge("workflow_revision" => latest["workflow_revision"]) : row.except("workflow_revision")
    end

    def self.answer(state, id:, text:, stops: [])
      question = question_for(state, id: id, stops: stops)
      raise Error, "no open question #{id}" unless question
      raise Error, "a human approval needs explicit approval" if question["kind"] == "approval"
      raise Error, "an answer cannot be empty" if text.to_s.strip.empty?
      save_answer(state, question: question, text: text)
    end

    def self.answer_batch(state, pairs:, stops: [])
      raise Error, "at least one answer is required" if pairs.empty?
      check_unique_questions!(pairs)
      updated = pairs.reduce(state) { |current, (id, text)| merge_answer(current, changes: answer(current, id: id, text: text, stops: stops)) }
      batch_changes(state, updated: updated)
    end

    def self.check_unique_questions!(pairs)
      seen = {}
      pairs.each do |id, _|
        raise Error, "duplicate question #{id}" if seen[id]
        seen[id] = true
      end
    end

    def self.merge_answer(state, changes:) = state.merge(changes.transform_keys(&:to_s))

    def self.batch_changes(original, updated:)
      changes = {answers: updated["answers"], questions: updated["questions"], status: updated["status"]}
      original["error"] && updated["error"].nil? ? changes.merge(error: nil) : changes
    end

    def self.question_for(state, id:, stops:)
      state.fetch("questions").find { |row| row["id"] == id } || stop_question(stops, id: id)
    end

    def self.stop_question(stops, id:)
      stop = stops.find { |row| row["stop_id"] == id }
      stop && {"id" => stop.fetch("stop_id"), "text" => stop.fetch("reason"), "kind" => "recurrence_stop"}
    end

    def self.save_answer(state, question:, text:)
      answers = state["answers"].merge(question["id"] => {"question" => question["text"], "answer" => text})
      remaining = state["questions"] - [question]
      status = remaining.empty? ? "paused" : "waiting_for_answers"
      changes = {answers: answers, questions: remaining, status: status}
      question["kind"] == "recurrence_stop" ? changes.merge(error: nil) : changes
    end

    # A reopened workflow gate gets a fresh attempt ID. Preserve its history,
    # but the same answer to the same prompt adds no evidence for a repair.
    def self.repair_input_count(state)
      state.fetch("answers").uniq do |id, reply|
        id.start_with?("workflow-") ? [reply["question"], reply["answer"].strip] : id
      end.size
    end

    def self.latest_revision(rows)
      revisions = rows.group_by { |row| row.fetch("revision") }
      raise Error, "conflicting harness state revisions" unless revisions.each_value.all? { |group| group.uniq.one? }
      revisions.max_by { |revision, _| revision }.last.first
    end
  end
end
