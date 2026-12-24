# frozen_string_literal: true

module Giraffe
  module Workflows
    # How one attempt of an added node ends: with a result, with a failure that may go back to BUILD, or, for an
    # advisory node, with a warning. It reads through the Gate it is mixed into.
    module GateOutcome
      # Records the gate's requirement as met unless the action already routed to repair.
      def explained
        result = yield
        explain(true, reason: result) unless result == :repaired
        result
      end

      def blocked!(blocked)
        update_record(blocked.record)
        settle(blocked.message) { NodeRepair.route?(run, context: context, node: node, blocked: blocked) }
      end

      def fail_gate(message)
        settle(message) { NodeRepair.route_loop?(run, context: context, node: node, failure: {record: record, message: message}) }
      end

      private

      def perform
        type.call(self)
      rescue Parked, Cancelled, RunLimitExceeded
        raise
      rescue Error => error
        type.advisory? ? advise(error.message) : raise
      end

      # An advisory node has its say, and the run goes on without it.
      def advise(message)
        keep("warnings" => [message])
        "Did not finish: #{message}"
      end

      # Records a failure. The block routes it back to BUILD when the node may do that, which also closes the attempt.
      def settle(message)
        raise Error, message if type.advisory?
        explain(false, reason: message)
        save_finished("failed", result: message)
        yield ? :repaired : stop!(message)
      end

      def stop!(message)
        journal.close(reason: message)
        raise Error, "#{node['name']} · #{message}"
      end

      def explain(met, reason:)
        context.record_requirements([Requirements.row("#{node['name']} #{node['kind']} completes with no blockers", met: met, reason: reason)])
      end
    end
  end
end
