# frozen_string_literal: true

require "json"
require "optparse"
require_relative "temper_grounding"

module PrGraph
  module Contracts
    class TemperGroundingCli
      USAGE = <<~USAGE
        Usage:
          temper_grounding.rb read [--context REF|none] [--project-url URL] [--brief FILE]
          temper_grounding.rb propose --read FILE --candidates FILE --pr URL --issue ID --team SLUG
      USAGE

      def initialize(grounding: TemperGrounding.new)
        @grounding = grounding
      end

      def run(argv)
        command = argv.shift
        puts JSON.pretty_generate(dispatch(command, options: parse_options(argv)))
      rescue TemperGrounding::DraftError, JSON::ParserError, Errno::ENOENT => e
        warn "ERROR: #{e.message}"
        exit 1
      end

      private

      attr_reader :grounding

      def parse_options(argv)
        options = {}
        build_parser(options).parse!(argv)
        options
      end

      def build_parser(options)
        OptionParser.new do |parser|
          %w[context project-url brief read candidates pr issue team].each { |name| parser.on("--#{name} VALUE") { |value| options[name] = value } }
        end
      end

      def dispatch(command, options:)
        case command
        when "read" then read(options)
        when "propose" then propose(options)
        else abort(USAGE)
        end
      end

      def read(options)
        brief = options["brief"] ? File.read(options["brief"]) : ""
        grounding.read(context: options["context"], project_url: options["project-url"], brief: brief)
      end

      def propose(options)
        validate_proposal_options!(options)
        read = JSON.parse(File.read(options["read"]))
        draft = JSON.parse(File.read(options["candidates"]))
        origin = TemperGrounding::Origin.new(pr: options["pr"], issue: options["issue"], team: options["team"])
        grounding.propose(read, draft: draft, origin: origin)
      end

      def validate_proposal_options!(options)
        missing = %w[read candidates pr issue team] - options.keys
        abort("#{USAGE}missing: #{missing.map { |name| "--#{name}" }.join(' ')}") if missing.any?
      end
    end
  end
end
