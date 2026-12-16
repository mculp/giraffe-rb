# frozen_string_literal: true

require "json"
require_relative "../logs/event_log"
require_relative "../logs/failure_log"

module PrGraph
  module Cli
    class Failures
      USAGE = "Usage: failures.rb validate|replay <failures.jsonl> <events.jsonl>"

      def self.call(argv) = new(argv.dup).call

      def initialize(argv)
        @argv = argv
      end

      def call
        usage! unless argv.size == 3
        run_command(argv[0], failures: argv[1], execution: argv[2])
      rescue ContractError, Errno::ENOENT, Errno::EACCES => error
        abort_with("ERROR: #{error.message}")
      end

      private

      attr_reader :argv

      def run_command(command, failures:, execution:)
        usage! unless %w[validate replay].include?(command)
        execution_events = EventLog.new.validate_file!(execution)
        projection = FailureLog.new.validate_file!(failures, execution_events: execution_events)
        render(command, projection: projection)
      end

      def render(command, projection:)
        return puts(JSON.pretty_generate(projection)) if command == "replay"
        puts "valid pr-graph failure v#{projection['failure_contract_version']} log: #{projection['last_seq']} event(s)"
      end

      def usage! = abort_with(USAGE)

      def abort_with(message)
        warn message
        exit 1
      end
    end
  end
end
