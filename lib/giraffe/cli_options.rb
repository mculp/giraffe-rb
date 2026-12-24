# frozen_string_literal: true

require "optparse"
require_relative "cli_answer"
require_relative "cli_help"
require_relative "resume_recovery"
require_relative "utf8"
require_relative "workflows/contract"

module Giraffe
  class CliOptions
    Request = Data.define(:command, :args, :options)
    VALUE_FLAGS = %w[config ticket-file project-file context database ticket destination request-id runs-dir workflow actor dir output].freeze
    TOGGLES = %w[dry-run background keep-edits discard-edits json write force].freeze
    INTEGER_FLAGS = %w[after expected-revision extra-turns interval limit max-build-attempts max-model-calls max-run-seconds].freeze
    INSPECTIONS = %w[observe artifact].freeze
    MUTATIONS = %w[resume promote harness answer approve cancel sync catalog_nodes propose_edit confirm_edit request_changes].freeze
    START_COMMANDS = %w[start project_start].freeze

    def initialize(argv)
      @command, *@args = Utf8.args(argv)
      @options = {}
    end

    def parse
      parser.parse!(args)
      help if !command || %w[-h --help].include?(command)
      validate
      Request.new(command: command, args: args, options: options)
    end

    def help(code = 0)
      puts parser
      exit code
    end

    private

    attr_reader :command, :args, :options

    def parser
      @parser ||= OptionParser.new(CliHelp::USAGE) { |opts| register_flags(opts) }
    end

    def register_flags(parser)
      VALUE_FLAGS.each { |flag| parser.on("--#{flag} VALUE") { |value| options[key(flag)] = value } }
      TOGGLES.each { |flag| parser.on("--#{flag}") { options[key(flag)] = true } }
      INTEGER_FLAGS.each { |flag| parser.on("--#{flag} N", Integer) { |value| options[key(flag)] = value } }
      CliAnswer.flags(parser, options: options)
      parser.on("-h", "--help") { help }
    end

    def key(flag) = flag.tr("-", "_").to_sym

    def validate
      start_flags
      init_flags
      number_flags
      return if MUTATIONS.include?(command) || START_COMMANDS.include?(command) || command == "project_tick"
      raise Error, "request flags require a write command" if options.values_at(:request_id, :expected_revision).any?
    end

    def number_flags
      interval_flag
      limit_flag
    end

    def limit_flag
      raise Error, "--runs-dir requires observe, artifact or runs" if options[:runs_dir] && !(INSPECTIONS + %w[runs]).include?(command)
      return unless options.key?(:limit)
      raise Error, "--limit requires runs" if command != "runs"
      raise Error, "--limit must be a positive integer" unless options[:limit].positive?
    end

    def interval_flag
      return unless options.key?(:interval)
      raise Error, "--interval requires project_run" unless command == "project_run"
      raise Error, "--interval must be 1..3600 seconds" unless options[:interval].between?(1, 3600)
    end

    def init_flags
      raise Error, "--json requires doctor, init or runs" if options[:json] && !%w[doctor init runs].include?(command)
      raise Error, "--dir requires init or control" if options[:dir] && !%w[init control].include?(command)
      raise Error, "--output, --write and --force require init" if options.values_at(:output, :write, :force).any? && command != "init"
    end

    def start_flags
      check_workflow_flag!
      raise Error, "--background requires start, resume or promote" if options[:background] && !%w[start resume promote project_start].include?(command)
      raise Error, "--dry-run requires start" if options[:dry_run] && command != "start"
      ResumeRecovery.check!(command, raw: options)
      CliAnswer.check!(command, options: options)
    end

    def check_workflow_flag!
      raise Error, "--workflow requires start" if options[:workflow] && !START_COMMANDS.include?(command)
      raise Workflows::Invalid, "Adopt PR requires pull request input." if options[:workflow] == Workflows::Contract::ADOPT_PR_ID && command == "start"
    end
  end
end
