# frozen_string_literal: true

module Giraffe
  class Control
    # Makes an approved pull request's base and head commits available in the
    # local object store without changing checked-out files, branches, or tags.
    class PullRequestFetch
      def initialize(config, git:, pull_request:)
        @config, @git, @pull_request = config, git, pull_request
      end

      def ensure_commits!
        missing = missing_commits
        return if missing.empty?
        verify_origin!
        fetch_missing(missing)
        raise Refusal, "pull_request" unless missing_commits.empty?
      end

      private

      attr_reader :config, :git, :pull_request

      def missing_commits
        pull_request.values_at("base_sha", "head_sha").uniq.reject { |sha| commit_present?(sha) }
      end

      def commit_present?(sha)
        git.resolve_commit(config["repo"], ref: sha) == sha
      rescue Error
        false
      end

      def verify_origin!
        urls = git.call(config["repo"], "remote", "get-url", "--all", "origin").lines.map(&:strip).reject(&:empty?)
        raise Refusal, "origin" unless urls.any? && urls.all? { |url| matching_origin?(url) }
      rescue Error
        raise Refusal, "origin"
      end

      def matching_origin?(url)
        name = url[Review::GITHUB_ORIGIN, 1]
        name&.delete_suffix(".git")&.casecmp?(config["github_repo"])
      end

      # Fetch only the approved objects, never a branch that could have moved.
      def fetch_missing(missing)
        git.call(config["repo"], "-c", "core.hooksPath=/dev/null", "fetch", "--no-tags", "--no-write-fetch-head",
                 "--no-recurse-submodules", "--refmap=", "origin", *missing)
      rescue Error
        raise Refusal, "pull_request"
      end
    end
  end
end
