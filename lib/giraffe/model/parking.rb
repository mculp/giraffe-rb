# frozen_string_literal: true

require_relative "../park_runtime"

module Giraffe
  class Model
    # How a call parks the run: the pause is one save carrying the time spent and any note a step keeps with it.
    module Parking
      # The runtime to save in the write that parks the run, so a pause is one revision and not two. A call still under
      # way is ended and billed first, or its bill would be a write after the pause.
      def park_runtime
        drop_early(grace: Alongside::GRACE_SECONDS)
        ParkRuntime.new(runtime: run.state.fetch("runtime"), guard: active_guard, note: park_note).call
      end

      # While the block runs, a park also saves what the note returns for the runtime it is handed.
      def noting_park(note)
        @park_note = note
        yield
      ensure
        @park_note = nil
      end

      private

      def park_on_questions!(output, request:, key:)
        return if output.fetch("questions").empty?
        run.update(status: "waiting_for_answers", questions: request.questions(output: output, key: key), runtime: park_runtime)
        raise Parked, "waiting for a person's answer"
      end
    end
  end
end
