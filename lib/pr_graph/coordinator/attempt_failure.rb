# frozen_string_literal: true

module PrGraph
  class Coordinator
    class AttemptFailure
      include Component

      def fail(node, attempt_id:, failure:, cancel_live_wakes: false)
        runtime.run_lock.with_lock do
          validate_failure!(node, failure: failure)
          closing = build_closing(node, attempt_id: attempt_id)
          build_failure(closing, failure: failure).fail(cancel_live_wakes: cancel_live_wakes)
        end
      end

      private

      def validate_failure!(node, failure:)
        error!("BUILD failures do not grant another writer; keep the BUILD attempt open") if node == runtime.run_policy.writer_node
        runtime.failure_log.validate_identity!(failure.failure_id, failure.revision)
      end

      def build_closing(node, attempt_id:)
        ClosingAttempt.new(runtime, node: node, attempt_id: attempt_id)
      end

      def build_failure(closing, failure:)
        FailureRecord.new(runtime, closing: closing, failure: failure)
      end
    end
  end
end
