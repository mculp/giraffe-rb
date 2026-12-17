# frozen_string_literal: true

require_relative "../../../scripts/event_log"
require_relative "../../../scripts/pr_ci_contract"

module Giraffe
  class Control
    # Validates PR control requests and GitHub CLI PR payloads against the
    # trusted repository configuration, rejecting cross-repo or malformed data.
    class PullRequestVerifier
      MAX_NUMBER = 9_007_199_254_740_991
      PR_URL = %r{\Ahttps://github\.com/([^/\s]+/[^/\s]+)/pull/([1-9][0-9]*)\z}i

      def initialize(config, command:)
        @config, @command = config, command
      end

      def parse_request(raw)
        raise Refusal, "pull_request" unless raw.is_a?(Hash) && (raw.keys - %w[number repository]).empty?
        raise Refusal, "pull_request" unless raw.key?("number")
        verify_requested_repo!(raw) if raw.key?("repository")
        parse_number(raw["number"])
      end

      def verify!(pr, number:)
        raise Refusal, "pull_request" unless pr.is_a?(Hash)
        repo = verify_identity!(pr, number: number)
        verify_same_repo!(pr, repo: repo)
        verify_content!(pr)
        metadata(number, repo: repo, refs: verify_refs!(pr))
      end

      private

      attr_reader :config, :command

      def parse_number(value)
        raise Refusal, "pull_request" unless value.is_a?(Integer) && value.positive? && value <= MAX_NUMBER
        value
      end

      def verify_requested_repo!(raw)
        repo = raw["repository"]
        raise Refusal, "pull_request" unless valid_repo?(repo) && repo.casecmp?(config["github_repo"])
      end

      def valid_repo?(value)
        value.is_a?(String) && PrGraph::PrCiContract::REPOSITORY_NAME.match?(value) && !value.match?(%r{/\.{1,2}\z})
      end

      def verify_identity!(pr, number:)
        raise Refusal, "pull_request" unless pr["number"] == number && pr["state"] == "OPEN"
        match = PR_URL.match(pr["url"].is_a?(String) ? pr["url"] : "")
        repo = match && match[1]
        raise Refusal, "pull_request" unless match && match[2].to_i == number && valid_repo?(repo)
        repo.casecmp?(config["github_repo"]) ? repo : raise(Refusal, "pull_request")
      end

      def verify_same_repo!(pr, repo:)
        raise Refusal, "pull_request" unless pr["isCrossRepository"] == false
        head_repo, head_owner = pr.values_at("headRepository", "headRepositoryOwner")
        head = head_repo.is_a?(Hash) && head_owner.is_a?(Hash) ? "#{head_owner['login']}/#{head_repo['name']}" : ""
        raise Refusal, "pull_request" unless valid_repo?(head) && head.casecmp?(repo)
      end

      def verify_refs!(pr)
        base_sha, head_sha, base_ref, head_ref = pr.values_at("baseRefOid", "headRefOid", "baseRefName", "headRefName")
        raise Refusal, "pull_request" unless valid_sha?(base_sha) && valid_sha?(head_sha)
        raise Refusal, "pull_request" unless valid_branch?(base_ref) && valid_branch?(head_ref)
        [base_sha.downcase, head_sha.downcase, base_ref, head_ref]
      end

      def verify_content!(pr)
        raise Refusal, "pull_request" unless pr["title"].is_a?(String) && !pr["title"].strip.empty?
        raise Refusal, "pull_request" unless pr["body"].nil? || pr["body"].is_a?(String)
        raise Refusal, "pull_request" unless hash_array?(pr["comments"]) && hash_array?(pr["reviews"])
      end

      def valid_sha?(value) = value.is_a?(String) && PrGraph::EventLog::GIT_SHA.match?(value)

      def valid_branch?(ref)
        return false unless ref.is_a?(String) && !ref.empty? && !ref.start_with?("-") && !ref.match?(/[[:cntrl:]]/)
        command.capture(["git", "check-ref-format", "refs/heads/#{ref}"], cwd: config["repo"])["status"].zero?
      end

      def hash_array?(value) = value.nil? || (value.is_a?(Array) && value.all?(Hash))

      def metadata(number, repo:, refs:)
        base_sha, head_sha, base_ref, head_ref = refs
        {"number" => number, "repository" => repo, "base_sha" => base_sha, "head_sha" => head_sha,
         "base_ref" => base_ref, "head_ref" => head_ref}
      end
    end
  end
end
