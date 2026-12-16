# frozen_string_literal: true

module Giraffe
  # A conditional gate the run decided not to start for this candidate is shown as skipped, with the rule and the
  # reason, so that it reads differently from a node that completed and from one outside the run's scope.
  module SkippedGate
    module_function

    def mark(run, row:, candidate:)
      record = run.state.fetch("runtime", {}).fetch("skipped_steps", {})[row["id"]]
      # A skip decided before any candidate existed (INVESTIGATE, REPRODUCE) is not tied to one and holds for all.
      return row unless record && (record["candidate_sha"].nil? || record["candidate_sha"] == candidate)
      row.merge("status" => "skipped", "skip" => record.slice("rule", "reason"))
    end
  end
end
