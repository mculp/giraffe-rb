# frozen_string_literal: true

require_relative "contract"
require_relative "../../../scripts/event_log"

module Giraffe
  module Workflows
    # Pull request adoption pins the worktree to the PR head and compares it
    # against the PR base without recording raw diffs in the journal.
    module AdoptPr
      SHA = PrGraph::EventLog::GIT_SHA

      def self.adopted?(workflow) = workflow&.dig("id") == Contract::ADOPT_PR_ID

      def self.validate_start!(config, ticket:)
        return unless adopted?(config["workflow_snapshot"])
        _base, head = commits!(ticket)
        raise Invalid, "Adopt PR requires base pinned to the pull request head." unless config["base"] == head
      end

      def self.diff(context)
        return unless adopted?(context.run.workflow)
        base, head = commits!(context.run.state["ticket"])
        verify_commits!(context, base: base, head: head)
        read_diff(context, base: base, head: head)
      end

      def self.read_diff(context, base:, head:)
        context.git.text_diff(context.worktree, base: base, head: head)
      rescue CommandLimit => error
        raise Error, "Adopt PR diff is incomplete and cannot be reviewed: #{error.message}"
      end

      def self.commits!(ticket)
        pr = ticket.is_a?(Hash) ? ticket["pull_request"] : nil
        base, head = pr.is_a?(Hash) ? pr.values_at("base_sha", "head_sha") : nil
        raise Invalid, "Adopt PR requires pull request commit metadata." unless sha?(base) && sha?(head)
        [base, head]
      end

      def self.verify_commits!(context, base:, head:)
        raise Invalid, "Adopt PR head commit mismatch." unless context.run.config["base"] == head && context.base_sha == head
        raise Invalid, "Worktree HEAD does not match the pinned pull request head." unless context.git.head(context.worktree) == head
        raise Invalid, "Adopted pull request base commit is unavailable." unless context.git.resolve_commit(context.worktree, ref: base) == base
      end

      def self.sha?(value) = value.is_a?(String) && SHA.match?(value)
    end
  end
end
