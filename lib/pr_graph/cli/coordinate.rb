# frozen_string_literal: true

require "json"
require_relative "../coordinator/coordinator"
require_relative "state_store"
require_relative "coordinate_activation"
require_relative "coordinate_requests"
require_relative "coordinate_parser"

module PrGraph
  module Cli
    class Coordinate
      USAGE = <<~USAGE
        Usage:
          coordinate.rb start <session> <NODE> [--worktree PATH] [--refresh]
          coordinate.rb partial <session> <NODE> <attempt-id> --note TEXT
          coordinate.rb wake <session> <NODE> <attempt-id> <kind> <state> [--wake-id UUID]
          coordinate.rb finish <session> <NODE> <attempt-id> [--findings N] [--pr N --candidate-sha SHA] [--disposition FILE]
          coordinate.rb complete ... (alias for finish; same arguments)
          coordinate.rb fail <session> <NODE> <attempt-id> --reason TEXT --failure-id ID --revision REV [--findings N]
            finish and fail accept --cancel-live-wakes to cancel the attempt's registered or armed wakes as it closes
          coordinate.rb reap-wakes <session> --reason TEXT
          coordinate.rb supersede <session> <NODE> <attempt-id> <stale-artifact-id> <replacement-artifact-id> --reason TEXT
          coordinate.rb resume|check <session> [--worktree PATH] [--offline]
          coordinate.rb resume-run|check-run <events.jsonl> [--worktree PATH] [--offline]
      USAGE

      def self.call(argv) = new(argv.dup).call

      def initialize(argv)
        @argv = argv
      end

      def call
        run
      rescue OptionParser::ParseError, ContractError, KeyError, Errno::ENOENT, Errno::EACCES, Errno::EEXIST, Errno::ENOTDIR => error
        abort_with("ERROR: #{error.message}")
      end

      private

      attr_reader :argv

      def run
        parsed = CoordinateParser.parse(argv) { usage! }
        state, events = resolve_state(parsed)
        result = dispatch(coordinator_for(state), parsed: parsed)
        result["active_state"] = CoordinateActivation.activate(state.fetch("events"), events: events) if parsed.command == "resume-run"
        puts JSON.pretty_generate(result)
      end

      def resolve_state(parsed)
        return run_file_state(parsed.session) if %w[resume-run check-run].include?(parsed.command)
        [StateStore.read_active(parsed.session, error_class: Coordinator::CoordinatorError,
                                incomplete: "active coordinator state is incomplete or mismatched"), nil]
      end

      def run_file_state(path)
        execution_path = File.expand_path(path)
        events = EventLog.new.validate_file!(execution_path)
        [{"events" => execution_path, "run_id" => events.first.fetch("run_id"), "session" => events.first.fetch("session")}, events]
      end

      def coordinator_for(state)
        Coordinator.new(execution_path: state.fetch("events"), run_id: state.fetch("run_id"), session: state.fetch("session"))
      end

      def dispatch(coordinator, parsed:)
        return dispatch_attempt(coordinator, parsed: parsed) if %w[start partial wake complete fail].include?(parsed.command)
        return dispatch_maintenance(coordinator, parsed: parsed) if %w[reap-wakes supersede].include?(parsed.command)
        dispatch_query(coordinator, parsed: parsed)
      end

      def dispatch_attempt(coordinator, parsed:)
        node, attempt_id, kind, wake_state = parsed.positionals
        opts = parsed.options
        return coordinator.start(node, worktree: opts[:worktree], refresh: opts.fetch(:refresh, false)) if parsed.command == "start"
        return coordinator.partial(node, attempt_id: attempt_id, note: opts.fetch(:note)) if parsed.command == "partial"
        dispatch_transition(coordinator, command: parsed.command, args: [node, attempt_id, kind, wake_state], options: opts)
      end

      def dispatch_transition(coordinator, command:, args:, options:)
        node, attempt_id, kind, wake_state = args
        return coordinator.wake(node, attempt_id: attempt_id, transition: CoordinateRequests.wake_transition(kind, state: wake_state, wake_id: options[:wake_id])) if command == "wake"
        return coordinator.complete(node, attempt_id: attempt_id, completion: CoordinateRequests.completion(options)) if command == "complete"
        coordinator.fail(node, attempt_id: attempt_id, failure: CoordinateRequests.failure(options), cancel_live_wakes: options.fetch(:cancel_live_wakes, false))
      end

      def dispatch_maintenance(coordinator, parsed:)
        return coordinator.reap_wakes(reason: parsed.options.fetch(:reason)) if parsed.command == "reap-wakes"
        node, attempt_id, stale, replacement = parsed.positionals
        correction = CoordinateRequests.replacement(stale, replacement: replacement, reason: parsed.options.fetch(:reason))
        coordinator.supersede_duplicate(node, attempt_id: attempt_id, replacement: correction)
      end

      def dispatch_query(coordinator, parsed:)
        opts = parsed.options
        return coordinator.resume(worktree: opts[:worktree], offline: opts.fetch(:offline, false)) if %w[resume resume-run].include?(parsed.command)
        coordinator.check(worktree: opts[:worktree], offline: opts.fetch(:offline, false))
      end

      def usage! = abort_with(USAGE)

      def abort_with(message)
        warn message
        exit 1
      end
    end
  end
end
