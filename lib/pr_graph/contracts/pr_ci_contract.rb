# frozen_string_literal: true

require "json"
require_relative "field_assertions"
require_relative "manifest_artifact"
require_relative "published_pull_request"
require_relative "ci_checks"

module PrGraph
  class PrCiContract
    class PrCiError < ContractError; end

    PUBLISH_KEYS = Contracts::PublishedPullRequest::PUBLISH_KEYS
    REPOSITORY_KEYS = Contracts::PublishedPullRequest::REPOSITORY_KEYS
    PULL_REQUEST_KEYS = Contracts::PublishedPullRequest::PULL_REQUEST_KEYS
    CI_KEYS = %w[authoritative_run_ids candidate_sha checks observed_at overall pr_number pull_request_id repository_id schema_version wake_id].freeze
    CHECK_KEYS = Contracts::CiChecks::CHECK_KEYS
    CHECK_STATES = Contracts::CiChecks::CHECK_STATES
    REPOSITORY_NAME = Contracts::PublishedPullRequest::REPOSITORY_NAME
    PR_IDENTITY = {
      "repository id" => %w[repository id], "repository name" => %w[repository name_with_owner],
      "pull request id" => %w[pull_request id], "pull request number" => %w[pull_request number],
      "base ref" => %w[pull_request base_ref], "head ref" => %w[pull_request head_ref]
    }.freeze

    # Reconciliation and crash recovery agree on identity. Each stage decides
    # separately whether the current head, draft flag and lifecycle are valid.
    def self.identity_errors(expected, live:)
      PR_IDENTITY.filter_map do |label, path|
        recorded = expected.dig(*path)
        label unless recorded && recorded == live.dig(*path)
      end
    end


    def initialize(checks: Contracts::FieldAssertions.new(error_class: PrCiError))
      @checks = checks
    end

    def validate_publish!(manifest, artifact: nil, pr: nil, candidate_sha: nil)
      build_publish_validator.validate!(manifest, artifact: artifact, pr: pr, candidate_sha: candidate_sha)
      manifest
    end

    def validate_ci!(manifest, artifact: nil, expected_pass: nil)
      validate_header!(manifest)
      authoritative = authoritative_checks(manifest)
      validate_state!(manifest, derived: overall(authoritative), expected_pass: expected_pass)
      build_artifact_check(manifest).validate!(artifact)
      manifest
    end

    private

    attr_reader :checks

    def validate_header!(manifest)
      checks.exact_keys!(manifest, fields: CI_KEYS, label: "CI manifest")
      checks.fail!("CI schema_version must be 1") unless manifest["schema_version"] == 1
      checks.timestamp!(manifest["observed_at"], label: "CI observed_at")
      validate_identity!(manifest)
      validate_checks!(manifest)
    end

    def validate_identity!(manifest)
      checks.identity!(manifest["repository_id"], label: "CI repository_id")
      checks.identity!(manifest["pull_request_id"], label: "CI pull_request_id")
      checks.fail!("CI pr_number is invalid") unless manifest["pr_number"].is_a?(Integer) && manifest["pr_number"].positive?
      checks.git_sha!(manifest["candidate_sha"], label: "CI candidate_sha")
      checks.uuid!(manifest["wake_id"], label: "CI wake_id")
    end

    def validate_checks!(manifest)
      checks.fail!("CI overall state is invalid") unless %w[pending passed failed].include?(manifest["overall"])
      checks.array!(manifest["checks"], label: "CI checks")
      checks.array!(manifest["authoritative_run_ids"], label: "CI authoritative_run_ids")
    end

    def authoritative_checks(manifest)
      authoritative = build_ci_checks.authoritative(manifest["checks"], candidate_sha: manifest["candidate_sha"])
      ids = authoritative.map { |check| check["run_id"] }.sort
      checks.fail!("CI authoritative run identities do not match rerun lineage") unless manifest["authoritative_run_ids"].uniq.sort == ids
      authoritative
    end

    def overall(authoritative)
      return "pending" if authoritative.empty? || authoritative.any? { |check| check["state"] == "pending" }
      return "failed" if authoritative.any? { |check| %w[failed cancelled].include?(check["state"]) }

      "passed"
    end

    def validate_state!(manifest, derived:, expected_pass:)
      checks.fail!("CI overall state does not match authoritative checks") unless manifest["overall"] == derived
      checks.fail!("CI cannot complete before checks pass") if expected_pass == true && derived != "passed"
      checks.fail!("CI failure requires an authoritative failed check") if expected_pass == false && derived != "failed"
    end

    def build_ci_checks
      Contracts::CiChecks.new(checks: checks)
    end

    def build_publish_validator
      Contracts::PublishedPullRequest.new(checks: checks)
    end

    def build_artifact_check(manifest)
      Contracts::ManifestArtifact.new(manifest, label: "CI", checks: checks)
    end
  end
end
