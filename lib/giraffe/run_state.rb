# frozen_string_literal: true

require_relative "errors"
require_relative "workflow_chain"

module Giraffe
  # An observer needs the same identity and revision checks as a writer,
  # without opening a mirror or requiring the original repository to exist.
  module RunState
    def self.latest(rows, id = nil)
      verify_rows!(rows, id)
      latest_revision(rows)
    end

    # The revision 1 state frozen at run start.
    def self.initial(rows, id = nil)
      verify_rows!(rows, id)
      rows.min_by { |row| row.fetch("revision") }
    end

    def self.verify_rows!(rows, id)
      raise Error, "local state journal is empty" if rows.empty?
      id ||= rows.first.fetch("run_id")
      raise Error, "harness state identity mismatch" unless rows.all? { |r| r["version"] == 1 && r["run_id"] == id }
      verify_workflow!(rows)
    end

    # Replaying the linked revision chain rejects forks, gaps, rewrites and other runs.
    def self.verify_workflow!(rows)
      workflow_chain(rows)
    end

    # The snapshot that was in force when the journal row at +position+ was written.
    def self.workflow_at(rows, position)
      raise Error, "no journal row at that position" unless position.is_a?(Integer) && position >= 0 && position < rows.size
      workflow_chain(rows.first(position + 1)).last.fetch("snapshot")
    end

    def self.workflow_chain(rows) = WorkflowChain.build(rows)

    def self.answer(state, id, text, stops: [])
      question = question_for(state, id, stops)
      raise Error, "no open question #{id}" unless question
      raise Error, "a human approval needs explicit approval" if question["kind"] == "approval"
      raise Error, "an answer cannot be empty" if text.to_s.strip.empty?
      save_answer(state, question, text)
    end

    def self.question_for(state, id, stops)
      state.fetch("questions").find { |row| row["id"] == id } || stop_question(stops, id)
    end

    def self.stop_question(stops, id)
      stop = stops.find { |row| row["stop_id"] == id }
      stop && {"id" => stop.fetch("stop_id"), "text" => stop.fetch("reason"), "kind" => "recurrence_stop"}
    end

    def self.save_answer(state, question, text)
      answers = state["answers"].merge(question["id"] => {"question" => question["text"], "answer" => text})
      changes = {answers: answers, questions: state["questions"] - [question], status: "paused"}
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
