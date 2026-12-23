# frozen_string_literal: true

require_relative "../../../../scripts/audit_scope"
require_relative "ac_audit_rejection"

module Giraffe
  module Steps
    class Verify
      # Projects the operator's decisions into the auditor's inputs and records
      # waivers from INVESTIGATE, independently of what the model returns.
      class AcceptanceAudit
        def initialize(context)
          @context = context
          @clause_ids = context.clause_ids
          @rulings = investigation_rulings
          @repro_report = reproduced_report
          @scope = PrGraph::AuditScope.new(@rulings)
        end

        def call(content, candidate:)
          context.ask("audit", inputs: inputs(content)) do |output|
            content["ac_audit"] = audit_record(output, candidate: candidate)
            contract.validate_shape!(content, clause_ids: clause_ids, candidate_sha: candidate, scope: rulings)
            yield output
          end
        end

        def required_outcomes = scope.required(clause_ids)

        def rejection(content, candidate:)
          reason = AcAuditRejection.new(contract, clause_ids: clause_ids).call(content, candidate: candidate, scope: rulings)
          park_for_evidence(content, candidate: candidate) if reason == AcAuditRejection::UNVERIFIABLE
          reason
        end

        private

        attr_reader :context, :clause_ids, :rulings, :scope, :repro_report

        def contract = context.ac_audit_contract

        def investigation_rulings
          context.artifact("investigation_report").fetch("scope_rulings", [])
        rescue Error
          []
        end

        def park_for_evidence(content, candidate:)
          id = "verify-evidence-#{context.attempt}-#{candidate}"
          return if context.run.state.fetch("answers").key?(id)
          rows = content.dig("ac_audit", "clauses").select { |row| row["verdict"] == "unverifiable" }
          reasons = rows.map { |row| "#{row['clause_id']}: #{row['reason']}" }
          context.ask_a_person(id, text: "Please provide evidence for #{candidate}. #{reasons.join(' ')}")
        end

        def inputs(content)
          triage = scope.inputs(context.artifact("triage_brief"))
          diff = context.git.diff(context.worktree, base: context.base_sha)
          evidence = { "diff" => diff, "checks" => content["checks"], "screenshots" => content["screenshots"].to_a }
          triage.merge(evidence, content.slice("screen_check_provenance"), repro_report ? { "repro_report" => repro_report } : {})
        end

        def audit_record(output, candidate:)
          names = repro_report ? %w[triage_brief repro_report] : ["triage_brief"]
          scope.record(output.slice("clauses", "missed").merge("candidate_sha" => candidate, "inputs" => names))
        end

        def reproduced_report
          report = context.artifact("repro_report")
          report if report["status"] == "reproduced"
        rescue Error
          nil
        end
      end
    end
  end
end
