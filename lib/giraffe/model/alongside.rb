# frozen_string_literal: true

require_relative "early_call"

module Giraffe
  class Model
    # Starts a read-only call the caller expects to need while it makes another. `call` then takes that result as its
    # own fresh paid call, so what is accepted, refused, retried and recorded is the same as asking in turn.
    module Alongside
      # How long a call nobody needs any more may run on, so that it is billed what it cost. A stopped call reports no
      # cost and keeps its whole reservation.
      GRACE_SECONDS = 60
      # The early call, and the other call with its one retry.
      CALLS = 3
      # Below this share of what is left, or the call budget if smaller, the calls are made in turn.
      SHARE_USD = 1.0

      def concurrent? = runner.respond_to?(:concurrent?) && runner.concurrent?

      # The block's value, with the request under way while it runs. However the block ends, so has the call.
      def alongside(request)
        @early = start_early(request)
        finished = false
        yield.tap { finished = true }
      ensure
        drop_early(grace: finished ? GRACE_SECONDS : 0)
      end

      private

      attr_reader :early

      def start_early(request)
        key = key_for(request)
        return if request.writable || ledger.output(key) || !room_alongside?
        task, selection = dispatch(request, key: key, limit: budget(share: 2))
        EarlyCall.new(claim_early(request, key: key, limit: task.budget_usd, selection: selection)) { runner.call(task) }
      end

      # The reservation comes last, so nothing that fails before the call starts leaves one behind.
      def claim_early(request, key:, limit:, selection:)
        before = git.fingerprint(repository_of(request))
        reservation = ledger.reserve(key, **selection, request: request, limit: limit)
        EarlyCall::Claim.new(key: key, request: request, reservation: reservation, before: before)
      end

      def room_alongside? = concurrent? && active_guard.room_for?(CALLS) && budget_left / 2 >= share_floor
      def share_floor = [*budget_caps, SHARE_USD].min

      # Using the answer is held to the run's deadline, as asking for it now would be. The call stays ours to stop until
      # it has ended, in case the wait is interrupted.
      def early_result(key)
        return unless early&.for?(key)
        active_guard.check_elapsed!(step: early.claim.request.role)
        early.wait
        @paid_calls = 1
        take_early
      end

      def take_early
        taken, @early = early, nil
        claim = taken.claim
        bill_early(taken).tap { guard_repository!(claim.request, repo: repository_of(claim.request), before: claim.before) }
      end

      def bill_early(call) = call.settled { settle(call.claim.reservation) { call.result } }

      # Another call is about to be budgeted. An early call that has ended holds only what it cost, and one still under
      # way is waited for when its reservation leaves too little. Its answer or failure is kept for whoever asks.
      def release_early
        return unless early && (early.ended? || budget_left < share_floor)
        early.wait
        bill_quietly(early)
      end

      def drop_early(grace:)
        return unless early
        early.wait(grace: grace)
        dropped, @early = early, nil
        bill_quietly(dropped)
      end

      # Bills a call for someone who did not ask for its answer. Its failure is not theirs.
      def bill_quietly(call)
        bill_early(call)
      rescue Error, SystemCallError
        nil
      end
    end
  end
end
