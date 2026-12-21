# frozen_string_literal: true

require "json"
require "optparse"
require_relative "request"
require_relative "selector"

module Giraffe
  module Auspecs
    # The command a repository registers as its selector tool. It exits 0 with a fallback in its output even when it
    # was called wrongly, because the workflow keeps a tool's outputs, and so the reason, only on a clean exit.
    class Cli
      def initialize(argv)
        @argv = argv
      end

      def call = puts(JSON.generate(result.to_h))

      private

      attr_reader :argv

      def result
        Selector.new(Request.build(**options)).call
      rescue OptionParser::ParseError => error
        Result.full(Fallback.build("invalid_request", detail: error.message).message)
      end

      def options
        found = {planner: []}
        rest = parser(found).tap { |parser| parser.require_exact = true }.parse(argv)
        raise OptionParser::NeedlessArgument, rest.first if rest.any?
        raise OptionParser::MissingArgument, "--config" unless found[:config]
        found
      end

      def parser(found)
        OptionParser.new do |parser|
          %i[root config base candidate].each { |name| parser.on("--#{name} VALUE") { |value| found[name] = value } }
          parser.on("--timeout SECONDS", Integer) { |value| found[:timeout] = value }
          parser.on("--planner ARG") { |value| found[:planner] << value }
        end
      end
    end
  end
end
