# frozen_string_literal: true

require "json"
require "optparse"
require_relative "../github/pr_ci"

module PrGraph
  module Cli
    class PrCi
      USAGE = <<~USAGE
        Usage:
          pr_ci.rb publish --repo OWNER/NAME --worktree PATH --base REF --head REF --title TEXT --body-file PATH [--pr NUMBER] [--timeout SECONDS]
          pr_ci.rb reconcile-ci --repo OWNER/NAME --pr NUMBER --candidate-sha SHA --wake-id UUID [--timeout SECONDS]
          pr_ci.rb validate publish|ci <file|->
      USAGE

      FLAGS = [
        ["--repo OWNER/NAME", :repo, nil], ["--worktree PATH", :worktree, nil], ["--base REF", :base, nil],
        ["--head REF", :head, nil], ["--title TEXT", :title, nil], ["--body-file PATH", :body_file, nil],
        ["--pr NUMBER", :pr_number, Integer], ["--candidate-sha SHA", :candidate_sha, nil],
        ["--wake-id UUID", :wake_id, nil], ["--timeout SECONDS", :timeout, Integer]
      ].freeze

      PUBLISH_REQUIRED = %i[repo worktree base head title body_file].freeze
      RECONCILE_REQUIRED = %i[repo pr_number candidate_sha wake_id].freeze

      def self.call(argv) = new(argv.dup).call

      def initialize(argv)
        @argv = argv
      end

      def call
        command = argv.shift || usage!
        return validate_payload if command == "validate"
        puts JSON.generate(execute(command, options: parse_options))
      rescue ContractError, JSON::ParserError, OptionParser::ParseError, Errno::ENOENT => error
        abort_with("ERROR: #{error.message}")
      end

      private

      attr_reader :argv

      def validate_payload
        usage! unless argv.size == 2
        kind, source = argv
        content = JSON.parse(source == "-" ? $stdin.read : File.read(source))
        validate_kind!(kind, content: content)
        puts JSON.generate("valid" => true, "kind" => kind, "schema_version" => 1)
      end

      def validate_kind!(kind, content:)
        contract = PrCiContract.new
        return contract.validate_publish!(content) if kind == "publish"
        return contract.validate_ci!(content) if kind == "ci"
        usage!
      end

      def parse_options
        options = {timeout: 30}
        build_parser(options).parse!(argv)
        usage! if argv.any? || !options[:timeout].positive?
        options
      end

      def build_parser(options)
        OptionParser.new { |parser| FLAGS.each { |definition| register_flag(parser, definition: definition, into: options) } }
      end

      def register_flag(parser, definition:, into:)
        flag, key, type = definition
        args = type ? [flag, type] : [flag]
        parser.on(*args) { |value| into[key] = value }
      end

      def execute(command, options:)
        adapter = GitHubPrCi.new(runner: CommandRunner.new(timeout_seconds: options[:timeout]))
        return run_publish(adapter, options: options) if command == "publish"
        return run_reconcile(adapter, options: options) if command == "reconcile-ci"
        usage!
      end

      def run_publish(adapter, options:)
        usage! unless PUBLISH_REQUIRED.all? { |key| options[key] }
        adapter.publish(**options.slice(*PUBLISH_REQUIRED, :pr_number))
      end

      def run_reconcile(adapter, options:)
        usage! unless RECONCILE_REQUIRED.all? { |key| options[key] }
        adapter.reconcile_ci(**options.slice(*RECONCILE_REQUIRED))
      end

      def usage! = abort_with(USAGE)

      def abort_with(message)
        warn message
        exit 1
      end
    end
  end
end
