# frozen_string_literal: true

module Giraffe
  # The runtime a run carries into its `waiting_for_answers` write: what it had, plus the time spent so far, plus
  # whatever a step noted to keep with the pause. Written in that one save, so nothing bumps the revision after it.
  class ParkRuntime
    def initialize(runtime:, guard:, note: nil)
      @runtime, @guard, @note = runtime, guard, note
    end

    def call
      spent = runtime.merge(guard.elapsed_checkpoint)
      note ? note.call(spent) : spent
    end

    private

    attr_reader :runtime, :guard, :note
  end
end
