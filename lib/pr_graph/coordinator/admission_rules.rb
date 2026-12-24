# frozen_string_literal: true

module PrGraph
  class Coordinator
    class AdmissionRules
      include Component

      OPEN_AT_DONE = "DONE requires all other attempts to be closed"

      def start_errors(node, state:, refresh: false)
        unavailable = unavailable_reason(node, state: state)
        return [unavailable] if unavailable

        errors_for(node, state: state, refresh: refresh)
      rescue CoordinatorError => e
        [e.message]
      end

      def runnable_nodes(state)
        return [[], {}] if state.fetch("terminal")

        PinnedGraph.with_cache { partition_runnable(state) }
      end

      private

      def unavailable_reason(node, state:)
        rules = runtime.run_policy.node_policy(node)
        return "#{node} is retired; its work runs inside BUILD" if runtime.pinned_workflow.retired_for_run?(node, state: state)
        return "#{node} was introduced after this run passed #{rules['introduced_before']}" if runtime.pinned_workflow.introduced_after_run?(node, state: state)

        "#{node} is skipped by the pinned workflow" if runtime.pinned_workflow.plan_skipped?(node)
      end

      def errors_for(node, state:, refresh:)
        errors = run_errors(node, state: state, refresh: refresh)
        errors.concat(contention_errors(node, attempts: runtime.attempt_index.open_attempts(state)))
        dependencies = runtime.admission_dependencies.dependency_errors(node, state: state, refresh: refresh)
        errors.concat(dependencies)
        errors + input_errors(node, state: state, prior_errors: errors)
      end

      def input_errors(node, state:, prior_errors:)
        return [] if prior_errors.any? { |message| message.start_with?("dependency") }

        runtime.artifact_inputs.input_errors(node, state: state)
      end

      def run_errors(node, state:, refresh:)
        errors = []
        errors << "--refresh is valid only for CI-WATCH and BOT-FEEDBACK" if refresh && !DELIVERY_REFRESH.key?(node)
        errors << "run is already terminal" if state.fetch("terminal")
        errors + Array(runtime.failure_resumes.recurring_failure_stop(state))
      end

      def contention_errors(node, attempts:)
        errors = []
        errors << "#{node} already has an open attempt" if attempts.any? { |attempt| attempt["node"] == node }
        message = authority_conflict(node, attempts: attempts)
        errors << message if message
        append_done_conflict(errors, node: node, attempts: attempts)
      end

      # An added node's open attempt does not make DONE unready here: the harness runs the nodes placed before a stage
      # once that stage is runnable. AttemptAdmission still refuses to start DONE until they are closed.
      def append_done_conflict(errors, node:, attempts:)
        others = attempts.reject { |attempt| attempt["node"] == "DONE" || runtime.run_policy.added_node_policy(attempt["node"]) }
        errors << OPEN_AT_DONE if node == "DONE" && others.any?
        errors
      end

      def authority_conflict(node, attempts:)
        writer = runtime.run_policy.writer_node
        return writer_contention(attempts) if node == writer

        "reader cannot start while BUILD holds mutation authority" if guarded?(node) && attempts.any? { |attempt| attempt["node"] == writer }
      end

      def writer_contention(attempts)
        guarded = attempts.select { |attempt| guarded?(attempt["node"]) }
        "writer contention with open lane(s): #{guarded.map { |attempt| attempt['node'] }.join(', ')}" if guarded.any?
      end

      def guarded?(node)
        runtime.run_policy.node_policy(node).fetch("mutation_guard")
      end

      def partition_runnable(state)
        unblocked = []
        blocked = {}
        runtime.policy.fetch("nodes").each_key { |node| classify(node, state: state, unblocked: unblocked, blocked: blocked) }
        [unblocked, blocked]
      end

      def classify(node, state:, unblocked:, blocked:)
        return if runtime.pinned_workflow.skipped_for_run?(node, state: state)

        errors = start_errors(node, state: state)
        errors.empty? ? unblocked << node : blocked[node] = errors
      end
    end
  end
end
