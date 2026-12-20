# frozen_string_literal: true

require "digest"
require_relative "../pull_request_summary"
require_relative "../workflows/skipped_inputs"
require_relative "publish/recovery"

module Giraffe
  module Steps
    # Pushes the verified candidate and opens its draft pull request. This can stop after GitHub has the pull request
    # and before the attempt ends, so a retry looks for the one it recorded before it makes another.
    class Publish
      def call(context, replay: false)
        @context = context
        candidate = verified_candidate
        number = draft_number(candidate, replay: replay)
        context.finish(pr: number, candidate_sha: candidate)
      end

      private

      attr_reader :context

      Draft = Data.define(:title, :file, :diff_sha256)
      private_constant :Draft

      def draft_number(candidate, replay:)
        saved = context.attempted_artifact("publish_manifest")
        return build_recovery.confirm!(saved, candidate: candidate) if saved
        raise Error, "missing draft record during Publish replay" if replay
        publish(candidate)
      end

      def build_recovery
        Recovery.new(github: context.github, repo: repo, expected_draft: draft_pr?)
      end

      def verified_candidate
        git.clean!(worktree)
        candidate = Workflows::SkippedInputs.record(context, family: "verification", stage: "VERIFY", fallback: "build_manifest").fetch("candidate_sha")
        raise Error, "verified candidate changed before publication" unless git.head(worktree) == candidate
        candidate
      end

      def publish(candidate)
        manifest = publish_description
        context.put("publish_manifest", content: manifest, candidate: candidate, perspective: "external_service")
        manifest.fetch("pull_request").fetch("number")
      end

      def publish_description
        draft = write_description(git.diff(worktree, base: context.base_sha))
        manifest = open_draft(draft)
        seed_description(manifest, draft: draft)
        manifest
      end

      # The model writes the pull request's title and body, and GitHub is handed the body as a file.
      def write_description(diff)
        written, summary = PullRequestSummary.generate(context, diff: diff)
        file = File.join(context.run.directory, "pr-body.md")
        File.write(file, summary, mode: "w", perm: 0o600)
        Draft.new(title: written.fetch("title"), file: file, diff_sha256: Digest::SHA256.hexdigest(diff))
      end

      def seed_description(manifest, draft:)
        id = manifest.dig("pull_request", "id")
        return if context.runtime.dig("description_baselines", id)
        baseline = {"diff_sha256" => draft.diff_sha256, "body_sha256" => Digest::SHA256.file(draft.file).hexdigest, "title" => draft.title}
        context.run.checkpoint_entry("description_baselines", key: id, value: baseline)
      end

      # Publication is a harness capability. A retried publish reuses a matching open PR and
      # validates GitHub's actual head SHA and draft state before recording success.
      def open_draft(draft)
        raise Error, "github_repo is required to publish a pull request" unless repo
        branch = context.artifact("worktree_manifest").fetch("branch")
        git.push(worktree, branch: branch)
        manifest = context.github.publish(**publish_arguments(draft, branch: branch))
        confirm_draft!(manifest)
      end

      def publish_arguments(draft, branch:)
        args = {repo: repo, worktree: worktree, base: context.run.config["pr_base"], head: branch, title: draft.title, body_file: draft.file}
        draft_pr? ? args : args.merge(draft: false)
      end

      def confirm_draft!(manifest)
        actual_draft = manifest.fetch("pull_request")["is_draft"]
        raise Error, draft_mismatch_message unless actual_draft == draft_pr?
        raise Error, "publication returned a different repository" unless manifest.dig("repository", "name_with_owner").casecmp?(repo)
        manifest
      end

      def draft_mismatch_message
        draft_pr? ? "publication did not produce a draft PR" : "publication produced a draft PR when pr_draft is false"
      end

      def draft_pr? = context.run.config.fetch("pr_draft", true)

      def git = context.git
      def worktree = context.worktree
      def repo = context.run.config["github_repo"]
    end
  end
end
