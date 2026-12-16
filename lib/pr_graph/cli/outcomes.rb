# frozen_string_literal: true

require "json"
require_relative "../contracts/outcome_contract"

module PrGraph
  module Cli
    class Outcomes
      USAGE = <<~USAGE
        Usage:
          outcomes.rb register <triage-brief.json>
          outcomes.rb plan <triage-brief.json> <implementation-plan.json> <test-plan.json>
      USAGE

      def self.call(argv) = new(argv.dup).call

      def initialize(argv)
        @argv = argv
        @validator = OutcomeContract.new
      end

      def call
        puts JSON.pretty_generate(dispatch(argv.shift || usage!))
      rescue JSON::ParserError => error
        abort_with("ERROR: invalid outcome JSON: #{error.message}")
      rescue ContractError, Errno::ENOENT, Errno::EACCES => error
        abort_with("ERROR: #{error.message}")
      end

      private

      attr_reader :argv, :validator

      def dispatch(command)
        return validate_register if command == "register"
        command == "plan" ? validate_plan : usage!
      end

      def validate_register
        usage! unless argv.size == 1
        validator.validate_register!(read_json(argv.first))
      end

      def validate_plan
        usage! unless argv.size == 3
        triage, implementation, tests = argv.map { |path| read_json(path) }
        validator.validate_plan!(triage, implementation_plan: implementation, test_plan: tests)
      end

      def read_json(path) = JSON.parse(File.read(path))
      def usage! = abort_with(USAGE)

      def abort_with(message)
        warn message
        exit 1
      end
    end
  end
end
