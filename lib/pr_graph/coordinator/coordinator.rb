# frozen_string_literal: true

require "digest"
require "fileutils"
require "forwardable"
require "json"
require "open3"
require "securerandom"
require "time"
require_relative "../../../scripts/artifact_log"
require_relative "../../../scripts/event_log"
require_relative "../../../scripts/failure_log"
require_relative "../../../scripts/feedback_contract"
require_relative "../../../scripts/github_feedback"
require_relative "../../../scripts/ac_audit_contract"
require_relative "../../../scripts/github_pr_ci"
require_relative "../../../scripts/lineage_contract"
require_relative "../../../scripts/outcome_contract"
require_relative "../../../scripts/outcome_coverage"
require_relative "../../../scripts/pinned_graph"
require_relative "../../../scripts/pr_ci_contract"
require_relative "../../../scripts/repro_contract"
require_relative "../../../scripts/spec_audit_contract"
require_relative "component"
require_relative "configuration"
require_relative "records"
require_relative "attempt_admission"
require_relative "attempt_signals"
require_relative "attempt_completion"
require_relative "attempt_failure"
require_relative "deferred_delivery"
require_relative "added_node_attempts"
require_relative "added_node_repair"
require_relative "repair_budget"
require_relative "artifact_storage"
require_relative "artifact_lineage"
require_relative "run_policy"
require_relative "run_lock"
require_relative "run_view"
require_relative "publication_view"
require_relative "run_state"
require_relative "attempt_index"
require_relative "admission_rules"
require_relative "pinned_workflow"
require_relative "lease_read"
require_relative "result_recovery"
require_relative "artifact_inputs"
require_relative "artifact_index"
require_relative "artifact_outputs"
require_relative "content_preflight"
require_relative "content_gate"
require_relative "plan_gate"
require_relative "verification_gate"
require_relative "run_outcomes"
require_relative "failure_queue"
require_relative "failure_resumes"
require_relative "lease_builder"
require_relative "worktree"
require_relative "manifest_files"
require_relative "run_resume"
require_relative "resume_worktree"
require_relative "pull_request"
require_relative "delivery_gate"
require_relative "live_ci"
require_relative "live_feedback"
require_relative "admission_dependencies"
require_relative "artifact_replacement"
require_relative "closing_attempt"
require_relative "completion_events"
require_relative "completion_record"
require_relative "event_projection"
require_relative "recorded_graph"
require_relative "failure_batch_index"
require_relative "failure_batch_validation"
require_relative "failure_events"
require_relative "failure_record"
require_relative "publish_completion"
require_relative "verification_preflight"
require_relative "runtime"

module PrGraph
  class Coordinator
    extend Forwardable

    class CoordinatorError < ContractError; end

    module DeliveryGateChanged
      attr_accessor :gate

      def self.for(gate, message:)
        CoordinatorError.new(message).extend(self).tap { |error| error.gate = gate }
      end
    end

    DELIVERY_REFRESH = {"CI-WATCH" => "ci_result", "BOT-FEEDBACK" => "bot_feedback"}.freeze
    ADDED_NODE_POLICY = RunPolicy::ADDED_NODE_POLICY
    PREFLIGHT_FAMILIES = ContentPreflight::PREFLIGHT_FAMILIES
    LIVE_WAKE_STATES = AttemptSignals::LIVE_WAKE_STATES

    private_constant :Runtime, :Component, :Identity, :Attempt, :Closure, :CoverageResult,
                     :OutputExpectation, :Review, :AttemptAdmission, :AttemptSignals, :AttemptCompletion,
                     :AttemptFailure, :DeferredDelivery, :AddedNodeAttempts, :AddedNodeRepair, :RepairBudget,
                     :ArtifactStorage, :ArtifactLineage, :RunPolicy, :RunLock, :RunView, :PublicationView,
                     :RunState, :AttemptIndex, :AdmissionRules, :PinnedWorkflow, :LeaseRead,
                     :ResultRecovery, :ArtifactInputs, :ArtifactIndex, :ArtifactOutputs,
                     :ContentPreflight, :ContentGate, :PlanGate, :VerificationGate, :RunOutcomes,
                     :FailureQueue, :FailureResumes, :LeaseBuilder, :Worktree, :ManifestFiles, :RunResume,
                     :ResumeWorktree, :PullRequest, :DeliveryGate, :LiveCi, :LiveFeedback,
                     :AdmissionDependencies, :ArtifactReplacement, :ClosingAttempt, :CompletionEvents,
                     :CompletionRecord, :EventProjection, :FailureBatchIndex, :FailureBatchValidation,
                     :FailureEvents, :FailureRecord, :PublishCompletion, :VerificationPreflight

    def_delegators :runtime, :execution_path, :run_id, :session, :policy

    def_delegators "runtime.attempt_admission", :start
    def_delegators "runtime.attempt_signals", :partial, :wake, :reap_wakes
    def_delegators "runtime.attempt_completion", :complete
    def_delegators "runtime.repair_budget", :loop_exit_holds?
    def_delegators "runtime.attempt_failure", :fail
    def_delegators "runtime.artifact_storage", :put_artifact, :supersede_duplicate
    def_delegators "runtime.run_resume", :resume, :check
    def_delegators "runtime.failure_resumes", :record_human_answer
    def_delegators "runtime.run_lock", :with_admission_lock, :recorded_view
    def_delegators "runtime.run_view", :snapshot, :read_view
    def_delegators "runtime.delivery_gate", :verify_done
    def_delegators "runtime.deferred_delivery", :defer_delivery
    def_delegators "runtime.added_node_attempts", :open_added_node, :close_added_node, :finish_added_node
    def_delegators "runtime.added_node_repair", :fail_added_node
    def_delegators "runtime.verification_gate", :validate_verification!
    def_delegators "runtime.plan_gate", :validate_plan!

    def initialize(execution_path:, run_id:, session:, configuration: Configuration.new)
      identity = Identity.new(execution_path: File.expand_path(execution_path), run_id: run_id, session: session)
      @runtime = Runtime.new(identity, configuration: configuration, manifest_writer: manifest_writer)
      runtime.run_policy.validate_identity!
      runtime.run_policy.validate_policy!
    end

    def replace_delivery(pr_ci_adapter: runtime.pr_ci_adapter, feedback_adapter: runtime.feedback_adapter)
      runtime.delivery = Delivery.new(pr_ci_adapter: pr_ci_adapter, feedback_adapter: feedback_adapter)
    end

    private

    attr_reader :runtime

    def manifest_writer
      ->(path, manifest:) { write_manifest!(path, manifest: manifest) }
    end

    def write_manifest!(path, manifest:)
      runtime.manifest_files.write_manifest!(path, manifest: manifest)
    end
  end
end
