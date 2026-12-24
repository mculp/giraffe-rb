# frozen_string_literal: true

require "digest"
require "json"
require_relative "../../errors"
require_relative "../../workflows/skipped_inputs"

module Giraffe
  module Steps
    class ReviewApp < PostPublication
      # The browser scenarios the plan asked for, and what the review app command reported for each. A scenario with no
      # result is a fault of the command, not of the candidate, so it stops the run instead of going back to BUILD.
      class PlannedScenarios
        STATUSES = %w[passed failed].freeze

        def self.from(context)
          plan = Workflows::SkippedInputs.artifact(context, family: "test_plan", stage: "PLAN")
          new(plan.to_h.fetch("scenarios", []), context: context)
        end

        def initialize(scenarios, context:)
          @scenarios, @context = scenarios, context
        end

        def empty? = scenarios.empty?
        def sha256 = Digest::SHA256.hexdigest(JSON.generate(scenarios))

        def run(deployment, candidate:, pr_number:, key:)
          results(context.review_app.run_scenarios(worktree: context.worktree, deployment: deployment, scenarios: scenarios,
                                                   candidate_sha: candidate, pr_number: pr_number, idempotency_key: key))
        end

        private

        attr_reader :scenarios, :context

        def results(report)
          rows = rows_by_id(report)
          missing = scenarios.map { |scenario| scenario["id"] } - rows.keys
          raise Error, "the review app command reported no result for planned scenario(s): #{missing.join(', ')}" if missing.any?
          scenarios.map { |scenario| result(scenario, row: rows.fetch(scenario["id"])) }
        end

        def rows_by_id(report)
          rows = report["scenarios"]
          valid = rows.is_a?(Array) && rows.all? { |row| row.is_a?(Hash) && STATUSES.include?(row["status"]) }
          raise Error, "the review app command must print scenarios, each with an id and a passed or failed status" unless valid
          unique_rows(rows)
        end

        def unique_rows(rows)
          repeated = rows.map { |row| row["id"] }.tally.select { |_id, count| count > 1 }.keys
          raise Error, "the review app command reported scenario(s) more than once: #{repeated.join(', ')}" if repeated.any?
          rows.to_h { |row| [row["id"], row] }
        end

        def result(scenario, row:)
          scenario.slice("id", "name", "outcome_ids").merge(row.slice("status", "reason"))
        end
      end
      private_constant :PlannedScenarios
    end
  end
end
