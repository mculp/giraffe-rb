# frozen_string_literal: true

require_relative "errors"
require_relative "build_interruptions"
require_relative "config"

module Giraffe
  # What a person asked for when resuming a run that a BUILD batch paused with edits in the tree: keep or discard them,
  # and optionally more turns for a unit that ran out. The request is checked first, then recorded as append-only runtime
  # entries before the harness runs. Pinned config and the call ledger are never touched.
  class ResumeRecovery
    MAX_TURNS = 200
    MAX_BUILD_ATTEMPTS = 20
    MAX_MODEL_CALLS = 500
    MAX_RUN_SECONDS = 86_400
    CEILINGS = {max_build_attempts: MAX_BUILD_ATTEMPTS, max_model_calls: MAX_MODEL_CALLS, max_run_seconds: MAX_RUN_SECONDS}.freeze
    SECTION = "build_recovery"

    FLAGS = %i[keep_edits discard_edits extra_turns max_build_attempts max_model_calls max_run_seconds].freeze

    def self.options(raw) = raw.slice(*FLAGS).compact

    # What can be said about a request before any run is read.
    def self.check!(command, raw:)
      given = options(raw)
      given.each_key { |key| raise Error, "--#{key.to_s.tr('_', '-')} requires resume" unless command == "resume" }
      raise Error, "--keep-edits and --discard-edits cannot be used together" if given.key?(:keep_edits) && given.key?(:discard_edits)
      check_limits!(given)
    end

    def self.check_limits!(given)
      check_amount!(given[:extra_turns])
      check_ceiling!(given: given, key: :max_build_attempts)
      check_ceiling!(given: given, key: :max_model_calls)
      check_ceiling!(given: given, key: :max_run_seconds)
    end

    def self.check_ceiling!(given:, key:)
      limit, flag, maximum = given[key], key.to_s.tr("_", "-"), CEILINGS.fetch(key)
      return unless limit
      raise Error, "--#{flag} must be a positive integer" unless limit.is_a?(Integer) && limit.positive?
      raise Error, "--#{flag} cannot exceed #{maximum}" if limit > maximum
    end

    def self.check_amount!(amount)
      return unless amount
      raise Error, "--extra-turns must be a positive integer" unless amount.is_a?(Integer) && amount.positive?
      raise Error, "--extra-turns would raise turns above #{MAX_TURNS}" if amount > MAX_TURNS
    end

    def initialize(run, options:)
      @run, @options = run, self.class.options(options)
    end

    def validate!
      self.class.check!("resume", raw: options)
      check_grant! if options[:extra_turns]
    end

    # Whether there is anything to record: flags were given, or an earlier discard must not outlive the resume that chose it.
    def pending?
      options.any? || run.state.fetch("runtime").fetch(SECTION, {})["mode"] == "discard"
    end

    def call
      validate!
      resume = run.state.fetch("revision") + 1
      record_mode(resume)
      grant(resume) if options[:extra_turns]
      raise_caps!
    end

    private

    attr_reader :run, :options

    def check_grant!
      raise Error, "--extra-turns requires a unit paused on max_turns" if exhausted.empty?
      exhausted.each { |entry| check_cap!(entry["unit_key"], amount: options[:extra_turns]) }
    end

    def grant(resume)
      exhausted.each { |entry| log.grant_turns!(entry["unit_key"], amount: options[:extra_turns], resume: resume) }
    end

    def log = BuildInterruptions.new(run)
    def exhausted = log.open_entries.select { |entry| entry["reason"] == "max_turns" }
    def pinned = Integer(run.config["max_turns"])

    def check_cap!(key, amount:)
      effective = pinned + (log.turn_grant(key)&.fetch("amount") || 0) + amount
      raise Error, "--extra-turns would raise turns to #{effective}; the limit is #{MAX_TURNS}" if effective > MAX_TURNS
    end

    # A choice is recorded with the resume that made it. A plain resume after a discard goes back to keeping.
    def record_mode(resume)
      current = run.state.fetch("runtime").fetch(SECTION, {})
      return unless explicit? || current["mode"] == "discard" || log.open_entries.any?
      history = current.fetch("history", []) + [{"mode" => mode, "resume" => resume}]
      run.checkpoint(SECTION, value: {"mode" => mode, "resume" => resume, "history" => history})
    end

    def raise_caps!
      raise_cap!("max_build_attempts", configured: run.config["max_build_attempts"].to_i) if options[:max_build_attempts]
      raise_cap!("max_model_calls", configured: configured_model_calls) if options[:max_model_calls]
      raise_cap!("max_run_seconds", configured: run.config.fetch("max_run_seconds", Config::DEFAULTS["max_run_seconds"]).to_i) if options[:max_run_seconds]
    end

    def configured_model_calls
      run.config.fetch("max_model_calls", Config::DEFAULTS["max_model_calls"]).to_i
    end

    def raise_cap!(key, configured:)
      run.checkpoint(key, value: [run.state.dig("runtime", key).to_i, configured, options[key.to_sym]].max)
    end

    def explicit? = options.values_at(:keep_edits, :discard_edits).any?
    def mode = options[:discard_edits] ? "discard" : "keep"
  end
end
