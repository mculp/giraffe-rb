# frozen_string_literal: true

module PrGraph
  class Coordinator
    class AttemptCompletion
      include Component

      def complete(node, attempt_id:, completion: Completion.new)
        runtime.run_lock.with_lock do
          closing = build_closing(node, attempt_id: attempt_id)
          operation = build_completion(closing, completion: completion)
          operation.complete
        end
      end

      private

      def build_closing(node, attempt_id:)
        ClosingAttempt.new(runtime, node: node, attempt_id: attempt_id)
      end

      def build_completion(closing, completion:)
        CompletionRecord.new(runtime, closing: closing, completion: completion)
      end
    end
  end
end
