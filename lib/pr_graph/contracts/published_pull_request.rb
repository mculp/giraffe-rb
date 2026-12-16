# frozen_string_literal: true

module PrGraph
  module Contracts
    class PublishedPullRequest
      PUBLISH_KEYS = %w[action observed_at pull_request repository schema_version].freeze
      REPOSITORY_KEYS = %w[id name_with_owner].freeze
      PULL_REQUEST_KEYS = %w[base_ref head_ref head_sha id is_draft number state updated_at url].freeze
      REPOSITORY_NAME = %r{\A[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_.-]{1,100}\z}.freeze

      def initialize(checks:)
        @checks = checks
      end

      def validate!(manifest, artifact:, pr:, candidate_sha:)
        validate_header!(manifest)
        validate_repository!(manifest["repository"])
        pull_request = manifest["pull_request"]
        validate_pull_request!(pull_request)
        validate_completion!(pull_request, artifact: artifact, pr: pr, candidate_sha: candidate_sha)
      end

      private

      attr_reader :checks

      def validate_header!(manifest)
        checks.exact_keys!(manifest, fields: PUBLISH_KEYS, label: "publish manifest")
        checks.fail!("publish schema_version must be 1") unless manifest["schema_version"] == 1
        checks.fail!("publish action is invalid") unless %w[created adopted reconciled].include?(manifest["action"])
        checks.timestamp!(manifest["observed_at"], label: "publish observed_at")
      end

      def validate_repository!(repository)
        checks.exact_keys!(repository, fields: REPOSITORY_KEYS, label: "publish repository")
        checks.identity!(repository["id"], label: "repository id")
        checks.fail!("repository name_with_owner is invalid") unless repository["name_with_owner"].to_s.match?(REPOSITORY_NAME)
      end

      def validate_pull_request!(pull_request)
        checks.exact_keys!(pull_request, fields: PULL_REQUEST_KEYS, label: "publish pull_request")
        validate_identity!(pull_request)
        checks.fail!("pull request is_draft must be a boolean") unless [true, false].include?(pull_request["is_draft"])
        checks.fail!("published pull request must be open") unless pull_request["state"] == "open"
        checks.timestamp!(pull_request["updated_at"], label: "pull request updated_at")
      end

      def validate_identity!(pull_request)
        checks.identity!(pull_request["id"], label: "pull request id")
        checks.fail!("pull request number is invalid") unless pull_request["number"].is_a?(Integer) && pull_request["number"].positive?
        %w[url base_ref head_ref].each { |field| checks.identity!(pull_request[field], label: "pull request #{field}") }
        checks.git_sha!(pull_request["head_sha"], label: "pull request head_sha")
      end

      def validate_completion!(pull_request, artifact:, pr:, candidate_sha:)
        expected_sha = candidate_sha || artifact && artifact["candidate_sha"]
        validate_candidate!(pull_request, sha: expected_sha)
        validate_artifact!(pull_request, artifact: artifact)
        checks.fail!("publish manifest PR number does not match completion") if pr && pull_request["number"] != pr.to_i
      end

      def validate_candidate!(pull_request, sha:)
        checks.fail!("publish manifest head SHA does not match the candidate") if sha && pull_request["head_sha"] != sha
      end

      def validate_artifact!(pull_request, artifact:)
        if artifact && artifact["input_sha"] != pull_request["head_sha"]
          checks.fail!("publish artifact input SHA does not match the pull request")
        end
      end
    end
  end
end
