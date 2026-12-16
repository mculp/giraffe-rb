# frozen_string_literal: true

module Giraffe
  # Why an attempt passed or blocked: each requirement it was held to, whether it was met, and the reason. Kept
  # bounded, and kept by attempt id so a past attempt can still be explained. A node passes only when at least one
  # requirement exists and every one is met; missing or invalid output is an unmet requirement, never a pass.
  module Requirements
    SECTION = "attempt_requirements"
    MAX_ROWS = 25
    MAX_TEXT = 300

    def self.row(name, met:, reason:)
      {"requirement" => clip(name), "status" => met ? "met" : "unmet", "reason" => clip(reason)}
    end

    def self.bound(rows)
      Array(rows).first(MAX_ROWS).map { |item| row(item["requirement"], met: item["status"] == "met", reason: item["reason"]) }
    end

    def self.passed?(rows) = !rows.empty? && rows.all? { |item| item["status"] == "met" }

    def self.outcome(rows) = passed?(rows) ? "passed" : "blocked"

    # Writes (or replaces) the list for an attempt, so a retried attempt reports its latest result.
    def self.record(run, attempt:, rows:)
      bounded = bound(rows)
      run.checkpoint_entry(SECTION, key: attempt, value: {"outcome" => outcome(bounded), "requirements" => bounded})
    end

    # The rows of a graph view, each attempt carrying its requirements and outcome.
    def self.expose(run, row:)
      records = run.state.fetch("runtime", {}).fetch(SECTION, {})
      attempts = row["attempts"].map { |attempt| attempt.merge(records.fetch(attempt["attempt_id"], {})) }
      row.merge("attempts" => attempts)
    end

    def self.clip(value) = value.to_s.byteslice(0, MAX_TEXT).to_s.scrub("")
  end
end
