# frozen_string_literal: true

require_relative "call_ledger"
require_relative "config"
require_relative "errors"

module Giraffe
  # Un-resettable run-level safety ceilings: active wall-clock time, total model calls, total BUILD attempts,
  # and loop ticks per harness invocation. Any breach raises RunLimitExceeded so Harness pauses cleanly in the ledger.
  class RunGuard
    MAX_LOOP_TICKS = 200
    ELAPSED_KEY = "elapsed_seconds"
    RESUME_FLAGS = {"max_model_calls" => "--max-model-calls", "max_build_attempts" => "--max-build-attempts", "max_run_seconds" => "--max-run-seconds"}.freeze

    def initialize(run, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, ledger: CallLedger.new(run))
      @run, @clock, @ledger = run, clock, ledger
      @started_at = clock.call
      @base_elapsed = run.state.dig("runtime", ELAPSED_KEY).to_f
      @ticks = 0
    end

    def check_advance!(projection:)
      step = current_step(projection)
      tick!(step: step)
      check_elapsed!(step: step)
      check_build_attempts!(projection)
    end

    def check_call!(role:)
      check_elapsed!(step: role)
      calls = charged_calls
      return unless calls >= max_model_calls
      breach!(cap: "max_model_calls", observed: calls, limit: max_model_calls, step: role)
    end

    # Whether this many more calls could start now without reaching a ceiling.
    def room_for?(calls) = elapsed_seconds < max_run_seconds && charged_calls + calls <= max_model_calls

    def elapsed_checkpoint = {ELAPSED_KEY => elapsed_seconds.round(3)}

    def record_elapsed!
      run.checkpoint(ELAPSED_KEY, value: elapsed_seconds.round(3))
    end

    def elapsed_seconds = base_elapsed + [clock.call - started_at, 0.0].max

    private

    attr_reader :run, :clock, :ledger, :started_at, :base_elapsed, :ticks

    def charged_calls = ledger.entries.count { |_key, entry| entry.key?("charge") }

    def tick!(step:)
      @ticks = ticks + 1
      return unless ticks > MAX_LOOP_TICKS
      breach!(cap: "max_loop_ticks", observed: ticks, limit: MAX_LOOP_TICKS, step: step)
    end

    def check_elapsed!(step:)
      elapsed = elapsed_seconds
      return unless elapsed >= max_run_seconds
      record_elapsed!
      breach!(cap: "max_run_seconds", observed: "#{elapsed.round(1)}s", limit: "#{max_run_seconds}s", step: step)
    end

    def check_build_attempts!(projection)
      attempts = build_attempt_count
      breached = open_build?(projection) ? attempts > max_build_attempts : (next_is_build?(projection) && attempts >= max_build_attempts)
      breach!(cap: "max_build_attempts", observed: attempts, limit: max_build_attempts, step: "BUILD") if breached
    end

    def open_build?(projection) = Array(projection["open_attempts"]).any? { |row| row["node"] == "BUILD" }
    def next_is_build?(projection) = Array(projection["runnable"]).include?("BUILD")
    def build_attempt_count = run.events.count { |event| event["e"] == "node" && event["node"] == "BUILD" && event["phase"] == "start" }

    def current_step(projection)
      open = Array(projection["open_attempts"]).first&.fetch("node", nil)
      open.nil? ? Array(projection["runnable"]).first || "workflow" : open
    end

    def max_run_seconds = raised_cap("max_run_seconds")
    def max_model_calls = raised_cap("max_model_calls")
    def max_build_attempts = raised_cap("max_build_attempts")

    def raised_cap(key)
      pinned = run.config.fetch(key, Config::DEFAULTS[key])
      [pinned.to_f, run.state.dig("runtime", key).to_f].max.then { |value| key == "max_run_seconds" ? value : value.to_i }
    end

    def breach!(cap:, observed:, limit:, step:)
      raise RunLimitExceeded, "run stopped at #{step}: reached #{cap} limit (#{observed}/#{limit}); #{hint(cap)}"
    end

    def hint(cap)
      flag = RESUME_FLAGS[cap]
      return "inspect or raise #{cap} before resuming" unless flag
      "inspect or raise #{cap} before resuming (bin/giraffe resume #{flag} N <run.jsonl>)"
    end
  end
end
