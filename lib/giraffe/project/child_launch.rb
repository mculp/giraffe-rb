# frozen_string_literal: true

module Giraffe
  module Project
    # A failed handoff may still be claimed by a late writer or resumed by an operator.
    class ChildLaunch
      def initialize(parent, node:)
        @parent, @node = parent, node
      end

      def pending? = state == "intent"
      def failed? = state == "failed"

      # The launcher already holds the parent lock during handoff.
      def record(result, error: nil)
        updated = error ? errors.merge(node => error) : errors.except(node)
        parent.update(child_launches: launches.merge(node => result), child_launch_errors: updated)
      end

      def reconcile(child)
        return unless stale?(child)
        parent.lock { record("started") if stale?(child) }
      end

      def failure
        detail = errors[node]
        detail.is_a?(String) && !detail.empty? ? "launch failed: #{detail}" : "launch failed"
      end

      private

      attr_reader :parent, :node

      def launches = parent.state.fetch("child_launches", {})
      def errors = parent.state.fetch("child_launch_errors", {})
      def state = launches[node]

      def stale?(child)
        return false unless child && parent.state.dig("children", node, "child_run_id") == child.id
        return errors.key?(node) if state == "started"
        (failed? || pending? || errors.key?(node)) && %w[running waiting_for_answers verified draft_pr delivered planned].include?(child.state["status"])
      end
    end
  end
end
