# frozen_string_literal: true

require_relative "../../../../scripts/audit_scope"
require_relative "ac_audit_rejection"

module Giraffe
  module Steps
    module Verify
      # Projects the operator's decisions into the auditor's inputs and records
      # waivers from INVESTIGATE, independently of what the model returns.
      class AcceptanceAudit
        def initialize(context)
          @context = context
          @clause_ids = context.clause_ids
          @rulings = context.artifact("investigation_report").fetch("scope_rulings", [])
          @scope = PrGraph::AuditScope.new(@rulings)
        end

        def call(content, candidate)
          @context.ask("audit", inputs(content)) do |output|
            content["ac_audit"] = audit_record(output, candidate)
            contract.validate_shape!(content, clause_ids: @clause_ids, candidate_sha: candidate, scope: @rulings)
            yield output
          end
        end

        def required_outcomes = @scope.required(@clause_ids)

        def rejection(content, candidate)
          AcAuditRejection.new(contract, @clause_ids).call(content, candidate, scope: @rulings)
        end

        private

        def contract = @context.ac_audit_contract

        def inputs(content)
          triage = @scope.inputs(@context.artifact("triage_brief"))
          diff = @context.git.diff(@context.worktree, @context.base_sha)
          triage.merge("diff" => diff, "checks" => content["checks"], "screenshots" => content["screenshots"].to_a)
        end

        def audit_record(output, candidate)
          audit = output.slice("clauses", "missed").merge("candidate_sha" => candidate, "inputs" => ["triage_brief"])
          @scope.record(audit)
        end
      end
    end
  end
end
