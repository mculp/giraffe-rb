# frozen_string_literal: true

module Giraffe
  module Steps
    class Verify
      # Why the acceptance audit alone rules a candidate out, or nil. Unmet and unverifiable clauses are red
      # whatever the spec audit says, so VERIFY skips that cost.
      class AcAuditRejection
        UNVERIFIABLE = "Acceptance criteria remain unverifiable"

        def initialize(contract, clause_ids:)
          @contract = contract
          @clause_ids = clause_ids
        end

        def call(content, candidate:, scope: [])
          contract.validate!(content, clause_ids: clause_ids, candidate_sha: candidate, scope: scope)
          UNVERIFIABLE if content.dig("ac_audit", "clauses").any? { |row| row["verdict"] == "unverifiable" }
        rescue PrGraph::AcAuditContract::AuditError => error
          error.message
        end

        private

        attr_reader :contract, :clause_ids
      end
    end
  end
end
