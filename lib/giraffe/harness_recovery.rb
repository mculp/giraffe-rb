# frozen_string_literal: true

require_relative "replay"

module Giraffe
  # How a harness picks the graph back up after a crash. It reads current_run and services from the harness it is mixed into.
  module HarnessRecovery
    private

    # The graph after finishing any result a crash left half recorded.
    def replayed_projection
      current_run.reload!.check_cancelled!
      projection = replay_pending(current_run.coordinator.resume(offline: true))
      projection["open_attempts"].empty? ? current_run.coordinator.check(offline: true) : projection
    end

    def replay_pending(projection)
      partial = projection.dig("recovery", "partial_results")
      partial.each { |result| replay(result) }
      partial.empty? ? projection : current_run.coordinator.resume(offline: true)
    end

    def replay(result) = Replay.new(run: current_run, services: services).call(result)
  end
end
