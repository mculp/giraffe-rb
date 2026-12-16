# frozen_string_literal: true

require_relative "contract"
require_relative "../run_state"

module Giraffe
  module Workflows
    # Routes a blocking tool gate failure (such as Sandi or a zero-test run) through the coordinator's
    # VERIFY -> BUILD red edge. Persists a recoverable pending_gate_repair intent before opening the
    # synthetic VERIFY attempt so an interruption never lets resume dispatch ordinary VERIFY.
    class GateRepair
      def self.route?(run, context, node, blocked)
        return false unless blocked.repairable? && run.respond_to?(:coordinator) && blocked.record["candidate_sha"]
        new(run, context, node, blocked.record).call(blocked.message)
        true
      end

      def self.recover!(run, worktree)
        pending = run.state.dig("runtime", "pending_gate_repair")
        return false unless pending
        finish_repair(run, worktree, pending)
        true
      end

      def self.finish_repair(run, worktree, pending)
        run.coordinator.fail_tool_gate(worktree: worktree, content: pending.fetch("content"),
                                       failure_id: pending.fetch("failure_id"), covered: pending.fetch("covered"))
        run.checkpoint("pending_gate_repair", nil)
      end

      def initialize(run, context, node, record)
        @run, @context, @node, @record = run, context, node, record
      end

      def call(message)
        content = feedback(message)
        @run.checkpoint("verification_feedback", content.merge("answers_seen" => RunState.repair_input_count(@run.state)))
        pending = {"content" => content, "failure_id" => failure_id(message), "covered" => @context.clause_ids}
        @run.checkpoint("pending_gate_repair", pending)
        self.class.finish_repair(@run, @context.worktree, pending)
      end

      private

      def feedback(message)
        {"candidate_sha" => @record.fetch("candidate_sha"), "checks" => [], "failures" => 1, "reason" => message,
         "tool_gate" => {"id" => @node["id"], "name" => @node["name"], "tool" => @node["tool"],
                         "evidence" => @record["evidence"], "selection" => @record["selection"]}.compact}
      end

      def failure_id(message)
        digest = Contract.digest([@node["id"], @node["tool"], @record["evidence"], message])[0, 16]
        "tool-gate:#{@node['id']}:#{digest}"
      end
    end
  end
end
