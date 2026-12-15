# frozen_string_literal: true

require_relative "contract"
require_relative "../run_state"

module Giraffe
  module Workflows
    # Routes a blocking tool gate failure (such as Sandi or a zero-test run) through the coordinator's
    # VERIFY -> BUILD red edge so BUILD receives the evidence and produces a new candidate commit.
    class GateRepair
      def self.route?(run, context, node, blocked)
        return false unless blocked.repairable? && run.respond_to?(:coordinator) && blocked.record["candidate_sha"]
        new(run, context, node, blocked.record).call(blocked.message)
        true
      end

      def initialize(run, context, node, record)
        @run, @context, @node, @record = run, context, node, record
      end

      def call(message)
        content = feedback(message)
        @run.checkpoint("verification_feedback", content.merge("answers_seen" => RunState.repair_input_count(@run.state)))
        @run.coordinator.fail_tool_gate(worktree: @context.worktree, content: content,
                                        failure_id: failure_id(message), covered: @context.clause_ids)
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
