# frozen_string_literal: true

module PrGraph
  class Coordinator
    class FailureResumes
      include Component

      def record_human_answer(question_id:, reason: nil)
        runtime.run_lock.with_lock { append_failure_resume(runtime.run_state.load_state.fetch("failure_queue"), question_id: question_id, reason: reason) }
      end

      def recurring_failure_stop(state)
        return unless state.dig("failure_queue", "stopped")

        stops = state.dig("failure_queue", "active_stops")
        last = state.dig("failure_queue", "findings").find { |finding| finding["occurrence_id"] == stops.last["triggering_occurrence_id"] }
        "run stopped by recurring failure(s): #{stops.map { |stop| stop['failure_id'] }.uniq.join(', ')}; last reason: #{last['reason']}"
      end

      private

      def append_failure_resume(queue, question_id:, reason:)
        lifted = queue.fetch("active_stops").map { |stop| stop.fetch("stop_id") }
        processed = queue.fetch("processed").map { |batch| batch.fetch("batch_id") }.sort
        return nil if lifted.empty? && (processed - queue.fetch("cleared_batch_ids")).empty?

        entry = resume_entry(question_id, lifted: lifted, processed: processed, reason: reason)
        runtime.failure_log.record_resume(runtime.failure_path, execution_path: runtime.execution_path, resume: entry)
      end

      def resume_entry(question_id, lifted:, processed:, reason:)
        text = reason || (lifted.any? ? "lifted recurring stop after human answer to #{question_id}" : "reset recurrence after human answer to #{question_id}")
        {"run_id" => runtime.run_id, "session" => runtime.session, "question_id" => question_id,
         "lifted_stop_ids" => lifted, "cleared_batch_ids" => processed, "reason" => text}
      end
    end
  end
end
