# frozen_string_literal: true

module PrGraph
  module Contracts
    class OutcomeProjection
      def initialize(run, clauses:, coverage:, checks:)
        @run = run
        @clauses = clauses
        @coverage = coverage
        @checks = checks
      end

      def project!(waived:, planned_uncovered:)
        validate_waivers!(waived)
        projection = build_projection(waived: waived)
        validate_terminal_results!(projection, planned_uncovered: planned_uncovered)
        projection
      end

      private

      attr_reader :run, :clauses, :coverage, :checks

      def validate_waivers!(waived)
        checks.object!(waived, label: "waived clauses")
        waived.each do |id, waiver|
          checks.fail!("waiver names unknown outcome clause #{id.inspect}") unless clauses.include?(id)
          validate_waiver!(waiver, id: id)
        end
      end

      def validate_waiver!(waiver, id:)
        checks.object!(waiver, label: "waiver for #{id}")
        checks.text!(waiver["reason"], label: "waiver #{id} reason")
        checks.text!(waiver["question_id"], label: "waiver #{id} question_id")
      end

      def build_evidence
        OutcomeEvidence.new(run.fetch("artifacts"))
      end

      def impact_history(evidence)
        run.fetch("manifests").filter_map do |attempt_id, manifest|
          result = manifest["result"]
          impact_record(attempt_id, result: result, evidence: evidence) if result
        end
      end

      def impact_record(attempt_id, result:, evidence:)
        attempt = run.fetch("attempts").fetch(attempt_id)
        impact = impact_for(attempt_id, result: result, attempt: attempt)
        coverage.validate_impact!(impact, clauses: clauses, artifacts: run.fetch("artifacts"))
        evidence.record(impact) if attempt["state"] == "closed"
        history_record(attempt_id, node: attempt.fetch("node"), result: result, impact: impact)
      end

      def history_record(attempt_id, node:, result:, impact:)
        {"attempt_id" => attempt_id, "node" => node, "result_state" => result.fetch("state"), "clauses" => impact.fetch("clauses")}
      end

      def impact_for(attempt_id, result:, attempt:)
        impact = result["outcome_impact"]
        checks.fail!("attempt result #{attempt_id} is missing outcome impact") unless impact
        checks.fail!("outcome impact identity mismatch for #{attempt_id}") unless impact["node"] == attempt["node"] && impact["attempt_id"] == attempt_id
        impact
      end

      def build_projection(waived:)
        evidence = build_evidence
        history = impact_history(evidence)
        projected = clauses.to_h { |id| [id, evidence.for_clause(id, waiver: waived[id])] }
        {"outcome_coverage_version" => coverage.version, "clauses" => projected}.merge(states(projected), "history" => history)
      end

      def states(projected)
        {"conflicts" => ids_in_state(projected, state: "conflicting"), "uncovered" => ids_in_state(projected, state: "uncovered"),
         "waived" => ids_in_state(projected, state: "waived")}
      end

      def ids_in_state(projected, state:)
        projected.select { |_, value| value["state"] == state }.keys
      end

      def validate_terminal_results!(projection, planned_uncovered:)
        run.fetch("manifests").each do |id, manifest|
          result = manifest["result"]
          next unless result && result["node"] == "DONE" && result["state"] != "deferred"

          validate_terminal!(disposition_for(result, id: id), projection: projection, planned_uncovered: planned_uncovered)
        end
      end

      def disposition_for(result, id:)
        disposition = result["outcome_disposition"]
        checks.fail!("DONE result #{id} is missing terminal outcome disposition") unless disposition
        disposition
      end

      def validate_terminal!(disposition, projection:, planned_uncovered:)
        requested = {"clauses" => disposition.fetch("clauses").map { |item| requested_item(item) }}
        expected = coverage.finalize!(requested, clauses: clauses, projection: projection, planned_uncovered: planned_uncovered)
        checks.fail!("terminal outcome disposition no longer matches current evidence") unless disposition == expected
      end

      def requested_item(item)
        value = {"outcome_id" => item.fetch("outcome_id"), "status" => item.fetch("status")}
        value["reason"] = item["reason"] if item["status"] != "covered"
        value
      end
    end
  end
end
