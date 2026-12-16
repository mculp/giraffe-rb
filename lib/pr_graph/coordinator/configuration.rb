# frozen_string_literal: true

require "forwardable"

module PrGraph
  class Coordinator
    class Logs
      attr_reader :event_log, :artifact_log, :lineage_contract, :failure_log

      def initialize(event_log: EventLog.new, artifact_log: ArtifactLog.new,
                     lineage_contract: LineageContract.new(artifact_log: artifact_log), failure_log: FailureLog.new(execution_log: event_log))
        @event_log = event_log
        @artifact_log = artifact_log
        @lineage_contract = lineage_contract
        @failure_log = failure_log
      end
    end

    class Audits
      attr_reader :ac_audit_contract, :spec_audit_contract

      def initialize(ac_audit_contract: AcAuditContract.new, spec_audit_contract: SpecAuditContract.new)
        @ac_audit_contract = ac_audit_contract
        @spec_audit_contract = spec_audit_contract
      end
    end

    class Evidence
      extend Forwardable

      attr_reader :outcome_contract, :outcome_coverage, :repro_contract
      def_delegators :audits, :ac_audit_contract, :spec_audit_contract

      def initialize(outcome_contract: OutcomeContract.new, outcome_coverage: OutcomeCoverage.new,
                     repro_contract: ReproContract.new, audits: Audits.new)
        @outcome_contract = outcome_contract
        @outcome_coverage = outcome_coverage
        @repro_contract = repro_contract
        @audits = audits
      end

      private

      attr_reader :audits
    end

    class Delivery
      attr_reader :pr_ci_adapter, :feedback_adapter, :pr_ci_contract, :feedback_contract

      def initialize(pr_ci_adapter: GitHubPrCi.new, feedback_adapter: GitHubFeedback.new,
                     pr_ci_contract: PrCiContract.new, feedback_contract: FeedbackContract.new)
        @pr_ci_adapter = pr_ci_adapter
        @feedback_adapter = feedback_adapter
        @pr_ci_contract = pr_ci_contract
        @feedback_contract = feedback_contract
      end
    end

    class Configuration
      extend Forwardable

      attr_reader :policy_path, :delivery
      def_delegators :logs, :event_log, :artifact_log, :lineage_contract, :failure_log
      def_delegators :evidence, :outcome_contract, :outcome_coverage, :repro_contract, :ac_audit_contract, :spec_audit_contract
      def_delegators :delivery, :pr_ci_adapter, :feedback_adapter, :pr_ci_contract, :feedback_contract

      def initialize(policy_path: nil, logs: Logs.new, evidence: Evidence.new, delivery: Delivery.new)
        @policy_path = policy_path || File.expand_path("../../../references/coordinator-policy-v1.json", __dir__)
        @logs = logs
        @evidence = evidence
        @delivery = delivery
      end

      private

      attr_reader :logs, :evidence
    end
  end
end
