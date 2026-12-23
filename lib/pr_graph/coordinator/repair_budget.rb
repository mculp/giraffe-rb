# frozen_string_literal: true

module PrGraph
  class Coordinator
    class RepairBudget
      include Component

      Attempt = Data.define(:node, :state, :findings)

      def loop_exit_holds?(exit_condition, **context)
        exit_holds?(exit_condition, attempt: Attempt.new(**context))
      end

      def validate_repair!(node, **context)
        attempt = Attempt.new(node: node, **context)
        edge = [node, runtime.run_policy.writer_node]
        declared = repair_loop_for(node)
        error!("#{node} has no declared red edge to #{runtime.run_policy.writer_node}") unless repair_edge_legal?(edge, declared: declared)
        check_repair_budget!(declared, attempt: attempt) if declared
      end

      private

      def exit_holds?(exit_condition, attempt:)
        ctx = {node: attempt.node, state: attempt.state, findings: attempt.findings, execution_path: runtime.execution_path,
               run_id: runtime.run_id, candidate: runtime.artifact_index.current_candidate(attempt.state)}
        PinnedGraph.loop_exit_holds?(exit_condition, ctx)
      end

      def repair_edge_legal?(edge, declared:)
        added = runtime.run_policy.added_node_policy(edge.first) &&
                runtime.event_log.added_repair_edges(runtime.execution_path, runtime.run_id).include?(edge)
        runtime.legal_edges.include?(edge) || declared || added
      end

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

      def check_repair_budget!(declared, attempt:)
        trigger = declared["trigger"]
        if exit_holds?(declared["exit"], attempt: attempt)
          error!("#{trigger} repair loop exit condition #{declared['exit']} already holds; nothing to repair")
        end
        validate_remaining!(declared, attempt: attempt)
      end

      def validate_remaining!(declared, attempt:)
        trigger = declared["trigger"]
        writer = runtime.run_policy.writer_node
        triggers = [trigger, attempt.node]
        edges = attempt.state.fetch("edges").select { |recorded| triggers.include?(recorded["from"]) && recorded["to"] == writer }
        error!("#{trigger} repair loop to #{writer} exhausted its retry budget of #{declared['retries']}") if spent(edges, state: attempt.state) >= declared["retries"]
      end

      # A re-check of bot feedback can queue a repair in place of one no BUILD began, so those edges share one retry.
      def spent(edges, state:)
        edges.filter_map { |edge| edge["from"] == FailureQueue::RECHECKED_NODE ? next_build(edge, state: state) : edge }.uniq.size
      end

      def next_build(edge, state:)
        builds = state.fetch("attempts").values.select { |attempt| attempt["node"] == runtime.run_policy.writer_node }
        builds.map { |attempt| attempt.fetch("start_seq") }.select { |seq| seq > edge.fetch("seq") }.min
      end
    end
  end
end
