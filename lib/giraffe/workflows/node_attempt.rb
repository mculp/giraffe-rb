# frozen_string_literal: true

require_relative "contract"

module Giraffe
  module Workflows
    # The coordinator's side of one attempt of an added node. A plan pinned before added nodes had attempts keeps to
    # the checkpoint alone, so a run already under way finishes by the rules it started with.
    class NodeAttempt
      def initialize(run:, node:, progress:, record:)
        @run, @node, @progress, @record = run, node, progress, record
      end

      def open
        run.coordinator.open_added_node(node["id"], attempt_id: record["attempt_id"], worktree: worktree) if progress.attempted?
      end

      def close(reason: nil)
        run.coordinator.close_added_node(node["id"], attempt_id: record["attempt_id"], reason: reason) if progress.attempted?
      end

      private

      attr_reader :run, :node, :progress, :record

      # A node a person decides holds no claim on the worktree, since it may wait for days. Workflows::Approval checks
      # the candidate when the decision is made.
      def worktree
        File.join(run.directory, "worktree") if record["candidate_sha"] && !NodeTypes.fetch(node["kind"]).person?
      end
    end
  end
end
