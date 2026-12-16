# frozen_string_literal: true

require "json"
require_relative "../logs/event_log"
require_relative "state_store"

module PrGraph
  module Cli
    class Events
      PROTECTED_LIFECYCLE_EVENTS = %w[node outcome edge wake publish done].freeze
      USAGE = "Usage: events.rb emit <session> <json|-> | validate <events.jsonl> | replay <events.jsonl>"

      def self.call(argv) = new(argv.dup).call

      def initialize(argv)
        @argv = argv
        @log = EventLog.new
      end

      def call
        dispatch(argv.shift || usage!)
      rescue JSON::ParserError => error
        abort_with("ERROR: invalid event JSON: #{error.message}")
      rescue ContractError, Errno::ENOENT, Errno::EACCES => error
        abort_with("ERROR: #{error.message}")
      end

      private

      attr_reader :argv, :log

      def dispatch(command)
        return emit_event if command == "emit"
        return validate_log if command == "validate"
        command == "replay" ? replay_log : usage!
      end

      def emit_event
        session, source = take_args(2)
        payload = JSON.parse(source == "-" ? $stdin.read : source)
        guard_protected!(payload)
        state = StateStore.read_active(session)
        puts JSON.generate(log.emit(state.fetch("events"), run_id: state.fetch("run_id"), session: session, payload: payload))
      end

      def guard_protected!(payload)
        return unless PROTECTED_LIFECYCLE_EVENTS.include?(payload["e"]) && ENV["PR_GRAPH_ALLOW_RAW_EVENTS"] != "1"
        raise ContractError, "#{payload['e']} is a protected lifecycle event; use scripts/coordinate.rb"
      end

      def validate_log
        events = log.validate_file!(take_args(1).first)
        puts "valid pr-graph v#{log.version} log: #{events.length} event(s)"
      end

      def replay_log
        path = take_args(1).first
        events = log.validate_file!(path)
        puts JSON.pretty_generate(log.validate_sequence!(events, path: path))
      end

      def take_args(count)
        usage! unless argv.size == count
        argv.shift(count)
      end

      def usage! = abort_with(USAGE)

      def abort_with(message)
        warn message
        exit 1
      end
    end
  end
end
