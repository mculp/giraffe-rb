# frozen_string_literal: true

require "forwardable"

module PrGraph
  class Coordinator
    class Runtime
      extend Forwardable

      attr_reader :policy
      def_delegators :identity, :execution_path, :run_id, :session
      def_delegators :configuration, :event_log, :artifact_log, :lineage_contract, :failure_log
      def_delegators :configuration, :outcome_contract, :outcome_coverage, :repro_contract, :ac_audit_contract, :spec_audit_contract
      def_delegators :configuration, :pr_ci_contract, :feedback_contract
      def_delegators :delivery, :pr_ci_adapter, :feedback_adapter
      attr_writer :delivery

      def initialize(identity, configuration:, manifest_writer:)
        @identity = identity
        @configuration = configuration
        @manifest_writer = manifest_writer
        @policy = read_policy(configuration.policy_path)
        @delivery = configuration.delivery
      end

      def artifact_path = execution_path.sub(/\.jsonl\z/, ".artifacts.jsonl")
      def failure_path = execution_path.sub(/\.jsonl\z/, ".failures.jsonl")
      def coordinator_dir = execution_path.sub(/\.jsonl\z/, ".coordinator")
      def manifest_path(attempt_id, kind:) = File.join(coordinator_dir, "#{attempt_id}.#{kind}.json")
      def legal_edges = @legal_edges ||= event_log.contract.fetch("graph").fetch("legal_edges")

      def write_manifest!(path, manifest:)
        manifest_writer.call(path, manifest: manifest)
      end

      def emit(payload)
        event_log.emit(execution_path, run_id: run_id, session: session, payload: payload)
      end

      def emit_many(payloads)
        event_log.emit_many(execution_path, run_id: run_id, session: session, payloads: payloads)
      end

      def attempt_admission = @attempt_admission ||= AttemptAdmission.new(self)
      def attempt_signals = @attempt_signals ||= AttemptSignals.new(self)
      def attempt_completion = @attempt_completion ||= AttemptCompletion.new(self)
      def attempt_failure = @attempt_failure ||= AttemptFailure.new(self)
      def deferred_delivery = @deferred_delivery ||= DeferredDelivery.new(self)
      def added_node_attempts = @added_node_attempts ||= AddedNodeAttempts.new(self)
      def added_node_repair = @added_node_repair ||= AddedNodeRepair.new(self)
      def repair_budget = @repair_budget ||= RepairBudget.new(self)
      def artifact_storage = @artifact_storage ||= ArtifactStorage.new(self)
      def artifact_lineage = @artifact_lineage ||= ArtifactLineage.new(self)
      def run_policy = @run_policy ||= RunPolicy.new(self)
      def run_lock = @run_lock ||= RunLock.new(self)
      def run_view = @run_view ||= RunView.new(self)
      def publication_view = @publication_view ||= PublicationView.new(self)
      def run_state = @run_state ||= RunState.new(self)
      def attempt_index = @attempt_index ||= AttemptIndex.new(self)
      def admission_rules = @admission_rules ||= AdmissionRules.new(self)
      def pinned_workflow = @pinned_workflow ||= PinnedWorkflow.new(self)
      def lease_read = @lease_read ||= LeaseRead.new(self)
      def result_recovery = @result_recovery ||= ResultRecovery.new(self)
      def artifact_inputs = @artifact_inputs ||= ArtifactInputs.new(self)
      def artifact_index = @artifact_index ||= ArtifactIndex.new(self)
      def artifact_outputs = @artifact_outputs ||= ArtifactOutputs.new(self)
      def content_preflight = @content_preflight ||= ContentPreflight.new(self)
      def content_gate = @content_gate ||= ContentGate.new(self)
      def plan_gate = @plan_gate ||= PlanGate.new(self)
      def verification_gate = @verification_gate ||= VerificationGate.new(self)
      def run_outcomes = @run_outcomes ||= RunOutcomes.new(self)
      def failure_queue = @failure_queue ||= FailureQueue.new(self)
      def failure_resumes = @failure_resumes ||= FailureResumes.new(self)
      def lease_builder = @lease_builder ||= LeaseBuilder.new(self)
      def worktree = @worktree ||= Worktree.new(self)
      def manifest_files = @manifest_files ||= ManifestFiles.new(self)
      def run_resume = @run_resume ||= RunResume.new(self)
      def resume_worktree = @resume_worktree ||= ResumeWorktree.new(self)
      def pull_request = @pull_request ||= PullRequest.new(self)
      def delivery_gate = @delivery_gate ||= DeliveryGate.new(self)
      def live_ci = @live_ci ||= LiveCi.new(self)
      def live_feedback = @live_feedback ||= LiveFeedback.new(self)

      def admission_dependencies = @admission_dependencies ||= AdmissionDependencies.new(self)
      def artifact_replacement = @artifact_replacement ||= ArtifactReplacement.new(self)
      def completion_events = @completion_events ||= CompletionEvents.new(self)
      def failure_batch_validation = @failure_batch_validation ||= FailureBatchValidation.new(self)
      def failure_events = @failure_events ||= FailureEvents.new(self)
      def publish_completion = @publish_completion ||= PublishCompletion.new(self)
      def verification_preflight = @verification_preflight ||= VerificationPreflight.new(self)

      private

      attr_reader :identity, :configuration, :manifest_writer, :delivery

      def read_policy(path)
        JSON.parse(File.read(path))
      rescue JSON::ParserError => error
        raise CoordinatorError, "invalid coordinator policy: #{error.message}"
      end
    end
  end
end
