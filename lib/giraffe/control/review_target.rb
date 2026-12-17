# frozen_string_literal: true

require "digest"
require "json"
require_relative "../git"

module Giraffe
  class Control
    # Review and start independently resolve the target. The approved commit remains pinned for WORKTREE.
    class ReviewTarget
      GITHUB_ORIGIN = %r{\A(?:https?://(?:[^/@]+@)?github\.com/|(?:ssh://)?git@github\.com[:/]|ssh://git@ssh\.github\.com:443/)([^/\s]+/[^/\s]+)\z}i

      Resolved = Data.define(:config, :workflow, :sha) do
        def fingerprint(id, subject:)
          Digest::SHA256.hexdigest(JSON.generate([id, config.data, subject, sha, workflow["digest"]]))
        end

        def pinned_config
          Config.new(config.data.merge("base" => sha), resolved: true, workflow_dirs: config.workflow_dirs).pinned(workflow)
        end

        def validate_launch!(input)
          raise Refusal, "dry_run" if config["dry_run"]
          id = input["request_id"]
          raise Refusal, "invalid" unless PrGraph::EventLog::UUID.match?(id.to_s)
          raise Refusal, "changed" unless input["fingerprint"] == fingerprint(id, subject: yield)
        end
      end

      attr_reader :git

      def initialize(config, git: Git.new)
        @config, @git = config, git
      end

      def workflow(workflow_id) = Workflows::Library.new(config).resolve(workflow_id)

      def resolve(workflow_id) = resolve_for(workflow(workflow_id))

      def resolve_for(plan, sha: nil)
        commit = sha || resolve_commit
        verify_origin if config["runner"] == "claude"
        verify_checkout
        Resolved.new(config: config, workflow: plan, sha: commit)
      end

      private

      attr_reader :config

      def resolve_commit
        git.resolve_commit(config["repo"], ref: config["base"])
      rescue Error
        raise Refusal, "base"
      end

      def verify_origin
        url = git.call(config["repo"], "remote", "get-url", "--push", "--all", "origin")
        name = url[GITHUB_ORIGIN, 1]
        raise Refusal, "origin" unless name&.delete_suffix(".git")&.casecmp?(config["github_repo"])
      rescue Error
        raise Refusal, "origin"
      end

      def verify_checkout
        git.clean!(config["repo"])
      rescue Error
        raise Refusal, "dirty"
      end
    end
  end
end
