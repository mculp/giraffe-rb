# frozen_string_literal: true

require "json"
require_relative "../logs/event_log"
require_relative "timeline"
require_relative "usage"
require_relative "report"

module PrGraph
  module Metrics
    class Cli
      def self.run(arguments)
        json = !arguments.delete("--json").nil?
        path = arguments.first
        abort "usage: metrics.rb <events.jsonl> [--json]" unless path && File.exist?(path)
        report(path, json: json)
      end

      def self.report(path, json:)
        events = EventLog.new.validate_file!(path)
        report = Report.new(File.basename(path, ".jsonl"), events: events)
        json ? puts(JSON.pretty_generate(report.to_h)) : report.print
      rescue ContractError, JSON::ParserError => error
        abort "invalid event stream: #{error.message}"
      end
      private_class_method :report
    end
  end
end
