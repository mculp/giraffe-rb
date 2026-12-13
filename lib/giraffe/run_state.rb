# frozen_string_literal: true

require_relative "errors"

module Giraffe
  # An observer needs the same identity and revision checks as a writer,
  # without opening a mirror or requiring the original repository to exist.
  module RunState
    def self.latest(rows, id = nil)
      raise Error, "local state journal is empty" if rows.empty?
      id ||= rows.first.fetch("run_id")
      raise Error, "harness state identity mismatch" unless rows.all? { |r| r["version"] == 1 && r["run_id"] == id }
      latest_revision(rows)
    end

    def self.answer(state, id, text)
      question = state.fetch("questions").find { |row| row["id"] == id }
      raise Error, "no open question #{id}" unless question
      raise Error, "an answer cannot be empty" if text.to_s.strip.empty?
      answers = state["answers"].merge(id => {"question" => question["text"], "answer" => text})
      {answers: answers, questions: state["questions"].reject { |row| row["id"] == id }, status: "paused"}
    end

    def self.latest_revision(rows)
      revisions = rows.group_by { |row| row.fetch("revision") }
      raise Error, "conflicting harness state revisions" unless revisions.each_value.all? { |group| group.uniq.one? }
      revisions.max_by { |revision, _| revision }.last.first
    end
  end
end
