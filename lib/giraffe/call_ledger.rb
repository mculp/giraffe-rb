# frozen_string_literal: true

require "securerandom"
require_relative "errors"
require_relative "model_usage"
require_relative "../../scripts/content_scan"

module Giraffe
  # What each model call cost and came to, kept in the run's state so it outlives the process that made the call.
  class CallLedger
    def initialize(run) = @run = run

    def entries = run.state.fetch("runtime").fetch("calls", {})
    def output(key) = entries.dig(key, "output")
    def refusal(key) = entries.dig(key, "refused")
    def reservation(key) = entries.dig(key, "reservation")
    def spent = entries.values.sum { |entry| entry.fetch("charge", 0.0) }

    # What a call came to. Neither carries a charge: the call itself was charged under its reservation.
    def keep(key, request:, output:, reservation: nil)
      write(key, entry: outcome(request, reservation: reservation).merge("output" => output))
    end

    def refuse(key, request:, reason:, reservation: nil)
      write(key, entry: outcome(request, reservation: reservation).merge("refused" => PrGraph::ContentScan.redact(reason)))
    end

    # Only the attempt in progress can ask again, and an output is as long as a model made it, so those of
    # earlier attempts leave the state. Whatever carries a charge stays.
    def retire_outcomes(attempt)
      current = entries.select { |_key, entry| entry.key?("charge") || entry["attempt"] == attempt }
      run.checkpoint("calls", value: current) unless current.size == entries.size
    end

    # An attempt that starts or resumes has none of its calls in flight, so one that never settled was interrupted.
    # Its reservation stays as it was.
    def interrupt_unsettled(attempt)
      entries.to_a.each do |key, entry|
        next unless entry["attempt"] == attempt && entry.key?("model") && entry["state"] == "started" && !entry.key?("ended")
        interrupted(key)
      end
    end

    # A call stopped before it returned, as by a cancel, keeps its reservation's charge.
    def interrupted(reservation) = write(reservation, entry: entries.fetch(reservation).merge("ended" => "interrupted"))

    def finish_attempt(node, extra: {})
      run.checkpoint("last_step", value: node) do
        {"calls" => entries.select { |_key, entry| entry.key?("charge") }}.merge(extra)
      end
    end

    # Returns the reservation, an entry of its own so that asking again keeps any earlier unknown charge. It names the
    # model the runner resolved for the call, nil when the runner uses none.
    def reserve(key, request:, limit:, **selection)
      "#{key}:#{SecureRandom.uuid}".tap do |reservation|
        retry_of = self.reservation(key) if refusal(key)
        entry = outcome(request, reservation: nil).merge("charge" => limit, "state" => "started", "retry_of" => retry_of).compact
        write(reservation, entry: entry.merge(model_fields(**selection)))
      end
    end

    def finished(reservation, usage:)
      return bill(reservation, state: "finished", usage: usage) if billable?(usage)
      record_tokens(reservation, usage: usage)
      raise InvalidOutput, "runner returned an invalid cost"
    end

    # A failed call that reported no usable cost keeps its reservation, and is marked as having ended.
    # A cancelled call was interrupted, not failed; either keeps its reservation unless it reported a cost.
    def stopped(reservation, error:) = error.is_a?(Cancelled) ? interrupted(reservation) : failed(reservation, usage: error.usage)

    def failed(reservation, usage:)
      return bill(reservation, state: "failed", usage: usage) if billable?(usage)
      record_tokens(reservation, usage: usage, ended: {"ended" => "failed"})
    end

    private

    attr_reader :run

    def model_fields(model: nil, effort: nil) = {"effort" => effort}.compact.merge("model" => model)

    def outcome(request, reservation:) = {"role" => request.role, "attempt" => request.attempt, "reservation" => reservation}.compact

    def billable?(usage) = usage.is_a?(Hash) && ModelUsage.valid_cost?(usage["cost_usd"])

    def bill(reservation, state:, usage:)
      write(reservation, entry: entries.fetch(reservation).merge("charge" => usage.fetch("cost_usd"), "state" => state, "usage" => usage))
    end

    def record_tokens(reservation, usage:, ended: {})
      tokens = ModelUsage.tokens(usage)
      tokens.merge!(usage.slice("models")) if usage.is_a?(Hash)
      return if tokens.empty? && ended.empty?
      entry = entries.fetch(reservation).merge(ended)
      write(reservation, entry: tokens.empty? ? entry : entry.merge("usage" => entry["usage"].to_h.merge(tokens)))
    end

    def write(key, entry:) = run.checkpoint_entry("calls", key: key, value: entry)
  end
end
