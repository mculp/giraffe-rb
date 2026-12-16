# frozen_string_literal: true

require "json"
require "optparse"
require_relative "../seed/runtime"

module PrGraph
  module Cli
    class Seed
      USAGE = <<~USAGE
        Usage:
          seed.rb prepare --plan FILE --script FILE --manifest FILE
          seed.rb execute --plan FILE --script FILE --manifest FILE --approved-sha SHA -- RUNNER [ARG ...]
          seed.rb validate plan|manifest FILE
          seed.rb key --run-id UUID --scenario ID --label LABEL

        The execute command appends the approved runner script as one final argument to RUNNER.
        For a review app, RUNNER is normally: bin/ops review-app runner --pr NUMBER
      USAGE

      KEY_FLAGS = [["--run-id UUID", :run_id], ["--scenario ID", :scenario], ["--label LABEL", :label]].freeze
      RUN_FLAGS = [["--plan FILE", :plan_path], ["--script FILE", :script_path],
                   ["--manifest FILE", :manifest_path], ["--approved-sha SHA", :approved_sha]].freeze

      def self.call(argv) = new(argv.dup).call

      def initialize(argv)
        @argv = argv
        @contract = SeedContract.new
      end

      def call
        dispatch(argv.shift || usage!)
      rescue ContractError, JSON::ParserError, OptionParser::ParseError, Errno::ENOENT => error
        abort_with("ERROR: #{error.message}")
      end

      private

      attr_reader :argv, :contract

      def dispatch(command)
        return validate_file if command == "validate"
        return emit_key if command == "key"
        return run_seed(command) if %w[prepare execute].include?(command)
        usage!
      end

      def validate_file
        usage! unless argv.size == 2
        kind, source = argv
        validate_kind!(kind, content: JSON.parse(File.binread(source)))
        puts JSON.generate("valid" => true, "kind" => kind, "schema_version" => 1)
      end

      def validate_kind!(kind, content:)
        return contract.validate_plan!(content) if kind == "plan"
        return contract.validate_manifest!(content) if kind == "manifest"
        usage!
      end

      def emit_key
        options = parse_flags(KEY_FLAGS, ordered: false)
        usage! if argv.any? || %i[run_id scenario label].any? { |key| options[key].nil? }
        puts contract.stable_key(options[:run_id], scenario_id: options[:scenario], label: options[:label])
      end

      def run_seed(command)
        options = parse_flags(RUN_FLAGS, ordered: true)
        usage! unless %i[plan_path script_path manifest_path].all? { |key| options[key] }
        runtime = SeedRuntime.new(contract: contract)
        result = invoke_runtime(runtime, command: command, options: options)
        emit_seed_result(runtime, result: result)
      end

      def invoke_runtime(runtime, command:, options:)
        plan = JSON.parse(File.binread(options.fetch(:plan_path)))
        return prepare_seed(runtime, plan: plan, options: options) if command == "prepare"
        argv.shift if argv.first == "--"
        runtime.execute(plan: plan, script_path: options.fetch(:script_path),
                        manifest_path: options.fetch(:manifest_path), approved_sha: options[:approved_sha], command: argv)
      end

      def prepare_seed(runtime, plan:, options:)
        usage! if argv.any?
        runtime.prepare(plan: plan, script_path: options.fetch(:script_path), manifest_path: options.fetch(:manifest_path))
      end

      def emit_seed_result(runtime, result:)
        runtime.captured_stdout.each_line { |line| $stderr.write(line) unless line.start_with?(SeedRuntime::RESULT_MARKER) }
        $stderr.write(runtime.captured_stderr)
        puts JSON.generate(result)
        exit 1 if %w[failed uncertain].include?(result.fetch("status"))
      end

      def parse_flags(definitions, ordered:)
        options = {}
        parser = OptionParser.new { |opts| definitions.each { |flag, key| opts.on(flag) { |value| options[key] = value } } }
        ordered ? parser.order!(argv) : parser.parse!(argv)
        options
      end

      def usage! = abort_with(USAGE)

      def abort_with(message)
        warn message
        exit 1
      end
    end
  end
end
