# frozen_string_literal: true

require_relative "contract"
require_relative "../run_state"

module Giraffe
  module Workflows
    # Routes a blocking added-node failure (tool, check, review) through a native coordinator attempt and
    # node -> BUILD repair edge (retiring the legacy synthetic VERIFY shim). Persists a crash-safe
    # pending_node_repair intent so an interruption finishes the transition back to BUILD on resume.
    class NodeRepair
      KEY = "pending_node_repair"

      def self.route?(run, context:, node:, blocked:)
        return false unless blocked.repairable? && run.respond_to?(:coordinator) && blocked.record["candidate_sha"]
        new(run: run, context: context, node: node, record: blocked.record).call(blocked.message)
        true
      end

      def self.route_loop?(run, context:, node:, failure:)
        record = failure.fetch(:record)
        return false unless run.respond_to?(:coordinator) && record["candidate_sha"] && declared_loop?(run, id: node["id"])
        new(run: run, context: context, node: node, record: record).call(failure.fetch(:message))
        true
      end

      def self.declared_loop?(run, id:)
        Array(run.workflow&.dig("loops")).any? { |entry| entry.is_a?(Hash) && entry["trigger"] == id && entry["target"] == "BUILD" }
      end

      def self.recover!(run, worktree:)
        pending = pending_repair(run.state)
        return false unless pending
        finish_repair(run, worktree: worktree, pending: pending)
        true
      end

      def self.pending_repair(state)
        runtime = state["runtime"]
        return nil unless runtime.is_a?(Hash)
        runtime.values_at(KEY, "pending_gate_repair").compact.first
      end

      def self.finish_repair(run, worktree:, pending:)
        node = pending["node"].then { |id| id.nil? ? pending.dig("content", "tool_gate", "id") : id }
        run.coordinator.fail_added_node(node, worktree: worktree, repair: pending)
        run.checkpoint(KEY, value: nil)
        run.checkpoint("pending_gate_repair", value: nil) if run.state.dig("runtime", "pending_gate_repair")
      end

      def initialize(run:, context:, node:, record:)
        @run, @context, @node, @record = run, context, node, record
      end

      def call(message)
        content = feedback(message)
        run.checkpoint("verification_feedback", value: content.merge("answers_seen" => RunState.repair_input_count(run.state)))
        pending = {"node" => node["id"], "content" => content, "failure_id" => failure_id(message), "covered" => context.clause_ids}
        run.checkpoint(KEY, value: pending)
        self.class.finish_repair(run, worktree: context.worktree, pending: pending)
      end

      private

      attr_reader :run, :context, :node, :record

      def feedback(message)
        {"candidate_sha" => record.fetch("candidate_sha"), "checks" => [], "failures" => 1, "reason" => message,
         "tool_gate" => {"id" => node["id"], "name" => node["name"], "tool" => node["tool"],
                         "evidence" => record["evidence"], "selection" => record["selection"]}.compact}
      end

      def failure_id(message)
        subject = node.values_at("tool", "kind").compact.first
        digest = Contract.digest([node["id"], subject, record["evidence"], message])[0, 16]
        "tool-gate:#{node['id']}:#{digest}"
      end
    end
  end
end
