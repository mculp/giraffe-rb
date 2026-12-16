# frozen_string_literal: true

module PrGraph
  class Coordinator
    class AttemptSignals
      include Component

      LIVE_WAKE_STATES = %w[registered armed].freeze

      def partial(node, attempt_id:, note:)
        runtime.run_lock.with_lock do
          attempt = find_open_attempt(node, attempt_id: attempt_id)
          runtime.emit(partial_payload(attempt, note: note))
        end
      end

      def wake(node, attempt_id:, transition:)
        runtime.run_lock.with_lock do
          attempt = find_open_attempt(node, attempt_id: attempt_id)
          runtime.emit(wake_payload(attempt, transition: transition))
        end
      end

      # Older recorded runs can contain live wakes on already closed attempts.
      def reap_wakes(reason:)
        error!("reap-wakes needs a reason") if reason.to_s.strip.empty?
        runtime.run_lock.with_lock { reap_closed_wakes(runtime.run_state.load_state, reason: reason) }
      end

      # A closed attempt can never touch its wakes again.
      def retire_live_wakes!(state, attempt_id:, cancel:)
        live = live_wakes(state).select { |wake| wake["attempt_id"] == attempt_id }
        return [] if live.empty?

        refuse_live_wakes!(live, attempt_id: attempt_id) unless cancel
        wake_retirement_payloads(live, note: "cancelled when attempt #{attempt_id} closed")
      end

      def live_wakes(state)
        state.fetch("wakes").values.select { |wake| LIVE_WAKE_STATES.include?(wake["state"]) }
      end

      private

      def find_open_attempt(node, attempt_id:)
        runtime.attempt_index.require_open_attempt!(runtime.run_state.load_state, node: node, attempt_id: attempt_id)
      end

      def partial_payload(attempt, note:)
        attempt.slice("node", "attempt_id", "iteration").merge("e" => "node", "phase" => "partial", "note" => note)
      end

      def wake_payload(attempt, transition:)
        id = wake_identity(transition)
        attempt.slice("node", "attempt_id").merge("e" => "wake", "wake_id" => id, "kind" => transition.kind, "state" => transition.state)
      end

      def wake_identity(transition)
        return registered_id(transition.wake_id) if transition.state == "registered"

        transition.wake_id || error!("#{transition.state} wake requires wake_id")
      end

      def registered_id(wake_id)
        error!("registered wake must not supply wake_id") if wake_id
        SecureRandom.uuid
      end

      def reap_closed_wakes(state, reason:)
        stranded = live_wakes(state).select { |wake| state.dig("attempts", wake["attempt_id"], "state") == "closed" }
        payloads = wake_retirement_payloads(stranded, note: reason)
        events = payloads.empty? ? [] : runtime.emit_many(payloads)
        {"reaped" => stranded.map { |wake| wake.fetch("wake_id") }, "events" => events}
      end

      def refuse_live_wakes!(live, attempt_id:)
        ids = live.map { |wake| "#{wake['wake_id']} (#{wake['state']})" }.join(", ")
        error!("attempt #{attempt_id} still has live wake(s) #{ids}; send each to fired, cancelled, or expired, or pass --cancel-live-wakes")
      end

      def wake_retirement_payloads(wakes, note:)
        wakes.flat_map do |wake|
          base = wake.slice("node", "attempt_id", "wake_id", "kind").merge("e" => "wake", "note" => note)
          (wake["state"] == "registered" ? %w[armed cancelled] : %w[cancelled]).map { |step| base.merge("state" => step) }
        end
      end
    end
  end
end
