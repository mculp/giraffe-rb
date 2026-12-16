# frozen_string_literal: true

require "optparse"
require_relative "record_destination"

module PrGraph
  # Only the orchestrator records a finished run. A skipped or failed upload never reopens DONE.
  class RunRecord
    TAG = "pr-graph-run"
    REASON_CHARS = Records::RecordSummary::REASON_CHARS
    SECRET = ContentScan::SECRET

    def initialize(cli: TemperCli.new)
      @cli = cli
    end

    def record(events_path, context:)
      reason = invalid_context(context)
      return {"skipped" => reason} if reason
      source = Records::RecordSource.new(events_path)
      return {"skipped" => "#{events_path} has no run_start event"} unless source.start
      record_source(source, context: context)
    end

    private

    attr_reader :cli

    def invalid_context(context)
      return "run recording is off" if context.to_s.empty? || context == "none"
      "#{context} is not a context ref (@owner/slug, +team/slug, or a UUID)" unless context.match?(TemperCli::CONTEXT_REF)
    end

    def record_source(source, context:)
      failures, attachments = source.failures, source.attachments
      state = Records::RecordState.new(source.state_path, context: context)
      return publication(source, state: state).record(failures, attachments: attachments) if state.context == context
      {"skipped" => "this run is recorded in #{state.context}"}
    end

    def publication(source, state:)
      Records::RecordPublication.new(source, state: state, destination: Records::RecordDestination.new(cli, state: state))
    end

    class Command
      def initialize(recorder: RunRecord.new)
        @recorder = recorder
      end

      def call(argv)
        options = parse(argv)
        puts JSON.pretty_generate(record(options))
      rescue JSON::ParserError, Errno::ENOENT => error
        abort("ERROR: #{error.message}")
      end

      private

      attr_reader :recorder

      def parse(argv)
        options = {}
        parser_for(options).parse!(argv)
        options
      end

      def parser_for(options)
        OptionParser.new do |parser|
          parser.on("--events PATH") { |value| options["events"] = value }
          parser.on("--context REF") { |value| options["context"] = value }
        end
      end

      def record(options)
        abort("Usage: run_record.rb --events <run>.jsonl [--context REF|none]") unless options["events"]
        context = options.fetch("context") { ENV.fetch("PR_GRAPH_RECORD_CONTEXT", "") }
        recorder.record(options["events"], context: context)
      end
    end
  end
end
