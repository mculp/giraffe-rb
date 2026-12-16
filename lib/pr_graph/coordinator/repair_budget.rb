# frozen_string_literal: true

module PrGraph
  class Coordinator
    class RepairBudget
      include Component

      def loop_exit_holds?(exit_condition, node:, state:, findings:)
        ctx = {node: node, state: state, findings: findings, execution_path: runtime.execution_path,
               run_id: runtime.run_id, candidate: runtime.artifact_index.current_candidate(state)}
        PinnedGraph.loop_exit_holds?(exit_condition, ctx)
      end

      def validate_repair!(node, state:, findings:)
        edge = [node, runtime.run_policy.writer_node]
        declared = repair_loop_for(node)
        added = runtime.run_policy.added_node_policy(node) && runtime.event_log.added_repair_edges(runtime.execution_path, runtime.run_id).include?(edge)
        error!("#{node} has no declared red edge to #{runtime.run_policy.writer_node}") unless runtime.legal_edges.include?(edge) || declared || added
        check_repair_budget!(declared, node: node, state: state, findings: findings) if declared
      end

      private

      def repair_loop_for(node)
        loops = runtime.event_log.declared_loops(runtime.execution_path, runtime.run_id)
        direct = loops.find { |entry| entry["trigger"] == node }
        return direct unless runtime.run_policy.added_node_policy(node)

        inherited_repair_loop(node, loops: loops, direct: direct)
      end

      def inherited_repair_loop(node, loops:, direct:)
        plan = PinnedGraph.plan_for(runtime.execution_path, runtime.run_id)
        before = Array(plan&.dig("nodes")).find { |entry| entry["id"] == node }&.fetch("before", nil)
        direct || (before && loops.find { |entry| entry["trigger"] == before })
      end

      def check_repair_budget!(declared, node:, state:, findings:)
        trigger = declared["trigger"]
        if loop_exit_holds?(declared["exit"], node: node, state: state, findings: findings)
          error!("#{trigger} repair loop exit condition #{declared['exit']} already holds; nothing to repair")
        end
        validate_remaining!(declared, node: node, state: state)
      end

      def validate_remaining!(declared, node:, state:)
        trigger = declared["trigger"]
        writer = runtime.run_policy.writer_node
        triggers = [trigger, node]
        used = state.fetch("edges").count { |recorded| triggers.include?(recorded["from"]) && recorded["to"] == writer }
        error!("#{trigger} repair loop to #{writer} exhausted its retry budget of #{declared['retries']}") if used >= declared["retries"]
      end
    end
  end
end
