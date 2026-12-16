# frozen_string_literal: true

require "json"
require_relative "field_assertions"
require_relative "manifest_artifact"
require_relative "feedback_item"
require_relative "feedback_threads"
require_relative "feedback_ledger"

module PrGraph
  class FeedbackContract
    class FeedbackError < ContractError; end

    MANIFEST_KEYS = %w[author_policy_version baseline_at candidate_sha feedback ledger observed_at overall pr_number pull_request_id repository_id schema_version threads wake_id].freeze
    FEEDBACK_KEYS = Contracts::FeedbackItem::FEEDBACK_KEYS
    AUTHOR_KEYS = Contracts::FeedbackItem::AUTHOR_KEYS
    THREAD_KEYS = Contracts::FeedbackThreads::THREAD_KEYS
    LEDGER_KEYS = Contracts::FeedbackLedger::LEDGER_KEYS
    OPTIONAL_LEDGER_KEYS = Contracts::FeedbackLedger::OPTIONAL_LEDGER_KEYS
    KINDS = Contracts::FeedbackItem::KINDS
    AUTHOR_CLASSIFICATIONS = Contracts::FeedbackItem::AUTHOR_CLASSIFICATIONS
    REMOTE_STATES = Contracts::FeedbackItem::REMOTE_STATES
    RESOLUTION_STATES = Contracts::FeedbackItem::RESOLUTION_STATES
    JUDGED_DECISIONS = Contracts::FeedbackLedger::JUDGED_DECISIONS
    SETTLED_FINDING_DECISIONS = Contracts::FeedbackLedger::SETTLED_FINDING_DECISIONS
    DECISIONS = Contracts::FeedbackLedger::DECISIONS
    OVERALL_STATES = %w[pending clean findings blocked].freeze
    SHA256 = /\A[0-9a-f]{64}\z/.freeze


    def initialize(checks: Contracts::FieldAssertions.new(error_class: FeedbackError))
      @checks = checks
    end

    def validate!(manifest, artifact: nil, expected_pass: nil)
      validate_header!(manifest)
      derived = derive_state!(manifest)
      validate_state!(manifest, derived: derived, expected_pass: expected_pass)
      build_artifact_check(manifest).validate!(artifact)
      manifest
    end

    # An automated inline comment, or an automated review with a body, carries findings that need a
    # fixed, declined, or not_actionable decision before the gate is clean.
    def self.actionable?(item)
      Contracts::FeedbackItem.actionable?(item)
    end

    private

    attr_reader :checks

    def validate_header!(manifest)
      checks.exact_keys!(manifest, fields: MANIFEST_KEYS, label: "feedback manifest")
      validate_versions!(manifest)
      validate_identity!(manifest)
      validate_collection_fields!(manifest)
    end

    def validate_versions!(manifest)
      checks.fail!("feedback schema_version must be 1") unless manifest["schema_version"] == 1
      policy = manifest["author_policy_version"]
      checks.fail!("feedback author_policy_version must be a positive integer") unless policy.is_a?(Integer) && policy.positive?
      checks.timestamp!(manifest["baseline_at"], label: "feedback baseline_at")
      checks.timestamp!(manifest["observed_at"], label: "feedback observed_at")
    end

    def validate_identity!(manifest)
      checks.identity!(manifest["repository_id"], label: "feedback repository_id")
      checks.identity!(manifest["pull_request_id"], label: "feedback pull_request_id")
      checks.fail!("feedback pr_number is invalid") unless manifest["pr_number"].is_a?(Integer) && manifest["pr_number"].positive?
      checks.git_sha!(manifest["candidate_sha"], label: "feedback candidate_sha")
      checks.uuid!(manifest["wake_id"], label: "feedback wake_id")
    end

    def validate_collection_fields!(manifest)
      checks.fail!("feedback overall state is invalid") unless OVERALL_STATES.include?(manifest["overall"])
      checks.array!(manifest["feedback"], label: "feedback")
      checks.array!(manifest["threads"], label: "feedback threads")
      checks.array!(manifest["ledger"], label: "feedback ledger")
    end

    def derive_state!(manifest)
      threads = build_threads.index(manifest["threads"])
      ledger = build_ledger(manifest["ledger"])
      identities = index_feedback!(manifest["feedback"], threads: threads)
      ledger.validate!(identities)
      ledger.checked_overall(identities.values)
    end

    def index_feedback!(items, threads:)
      validator = build_item_validator
      items.each_with_object({}) do |item, identities|
        validator.validate!(item, threads: threads)
        index_item!(identities, item: item)
      end
    end

    def index_item!(identities, item:)
      id = item["feedback_id"]
      checks.fail!("duplicate feedback identity #{id}") if identities.key?(id)
      identities[id] = item
    end

    def validate_state!(manifest, derived:, expected_pass:)
      checks.fail!("feedback overall state does not match the processing ledger") unless manifest["overall"] == derived
      checks.fail!("automated feedback cannot complete before it is clean") if expected_pass == true && derived != "clean"
      checks.fail!("automated feedback failure requires a processed finding") if expected_pass == false && derived != "findings"
    end

    def build_ledger(entries)
      Contracts::FeedbackLedger.new(entries, checks: checks)
    end

    def build_threads
      Contracts::FeedbackThreads.new(checks: checks)
    end

    def build_item_validator
      Contracts::FeedbackItem.new(checks: checks)
    end

    def build_artifact_check(manifest)
      Contracts::ManifestArtifact.new(manifest, label: "feedback", checks: checks)
    end
  end
end
