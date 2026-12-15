# frozen_string_literal: true

require_relative "errors"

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

    # A pre-workflow journal has no pin anywhere. A later revision cannot
    # discard an existing pin or replace it with another valid definition.
    def self.verify_workflow!(rows)
      snapshot = rows.first.dig("config", "workflow_snapshot")
      raise Error, "workflow changed between revisions" unless rows.all? { |r| r.dig("config", "workflow_snapshot") == snapshot }
    end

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
