# frozen_string_literal: true

require_relative "stack_rebase_git"

module Giraffe
  module Project
    # Keep the original range until the lease succeeds. A later hop starts at the last pushed range.
    class StackRebaseJournal
      def self.pushed(project, node:, run_id:)
        row = project.state.dig("runtime", "stack_rebases", node)
        row if row && row["child_run_id"] == run_id && row["state"] == "pushed"
      end

      def initialize(project, entry:, branch:, target:)
        @project, @entry, @branch, @target = project, entry, branch, target
      end

      def source(remote)
        confirm if saved["state"] == "prepared" && saved["head_sha"] == remote.head
        return StackRange.new(saved["base_sha"], saved["head_sha"]) if saved["state"] == "pushed"
        return StackRange.new(saved["old_base_sha"], saved["old_head_sha"]) if saved.any?
        StackRange.new(entry.base_sha, entry.pub["head_sha"])
      end

      def candidate(source, onto:, &)
        return reuse if saved["to"] == target && saved["base_sha"] == onto && saved["state"] != "pushed"
        prepare(attempt(source, onto: onto), &)
      end

      def confirm = save(saved.merge("state" => "pushed"))

      private

      attr_reader :project, :entry, :branch, :target

      def prepare(record)
        yield.tap { |head| save(record.merge("state" => "prepared", "head_sha" => head)) }
      rescue RebaseConflict
        save(record.merge("state" => "conflict"))
        raise
      end

      def reuse
        raise RebaseConflict, "rebase conflicts with the new base" if saved["state"] == "conflict"
        saved.fetch("head_sha")
      end

      def identity = {"child_run_id" => entry.run_id, "pr" => entry.pub["number"], "branch" => branch}

      def saved
        row = project.state.dig("runtime", "stack_rebases", entry.node)
        row && row.slice(*identity.keys) == identity ? row : {}
      end

      def attempt(source, onto:)
        identity.merge("to" => target, "base_sha" => onto, "old_base_sha" => source.base, "old_head_sha" => source.head)
      end

      def save(value) = project.checkpoint_entry("stack_rebases", key: entry.node, value: value)
    end

    # Called under the project writer lock, before the GitHub edit, including when GitHub already moved the base.
    class StackRebaser
      SHA = /\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/

      def initialize(project, entry:, live:, route:)
        @project, @entry, @live, @route = project, entry, live, route
      end

      def call
        return unless entry.pub["head_sha"]
        verify_branch!
        remote = git.fetch(branch, target: target)
        source = verified_source(remote)
        rewrite(source, onto: remote.base) unless git.ancestor?(source.base, of: remote.base)
      end

      private

      attr_reader :project, :entry, :live, :route

      def target = route.target
      def branch = live["headRefName"]
      def git = @git ||= StackRebaseGit.new(Config::RepoLocation.git_root(project.config))
      def journal = @journal ||= StackRebaseJournal.new(project, entry: entry, branch: branch, target: target)

      def verify_branch!
        return if live["isCrossRepository"] == false && entry.branches.include?(branch) && branch != target
        raise Error, "cannot verify the published child branch on origin"
      end

      def verified_source(remote)
        raise StaleStackHead, "rewritten upstream branch has moved" if route.rewritten_tip && remote.base != route.rewritten_tip
        source = journal.source(remote)
        raise StaleStackHead, "remote head differs from the recorded child head" unless remote.head == source.head && live["headRefOid"] == source.head
        raise Error, "missing recorded child base SHA" unless SHA.match?(source.base.to_s)
        source
      end

      def rewrite(source, onto:)
        raise Error, "skipped: child run is #{entry.status}, rebase requires delivery" unless entry.status == "delivered"
        entry.child.lock(expected_revision: entry.child.state["revision"]) do
          head = journal.candidate(source, onto: onto) { git.replay(source, onto: onto) }
          publish(head, expected: source.head)
        end
      end

      def publish(head, expected:)
        project.check_cancelled!
        git.push(branch, head: head, expected: expected)
        journal.confirm
      end
    end
  end
end
