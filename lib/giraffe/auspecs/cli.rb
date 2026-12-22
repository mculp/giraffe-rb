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
      VALUE_FLAGS = {"--root" => :root, "--config" => :config, "--base" => :base, "--candidate" => :candidate}.freeze
      FLAGS = [*VALUE_FLAGS.keys, "--timeout", "--planner"].freeze

      def initialize(argv)
        @argv = argv
      end

      def call = puts(output)

      private

      attr_reader :argv

      def output
        found = options
        return usage if found == :help
        JSON.generate(Selector.new(Request.build(**found)).call.to_h)
      rescue OptionParser::ParseError => error
        JSON.generate(Result.full(Fallback.build("invalid_request", detail: error.message).message).to_h)
      end

      def options
        found = {planner: []}
        rest = parse(argv.dup, found: found)
        return :help if rest == :help
        validate!(found, rest: rest)
      end

      def validate!(found, rest:)
        raise OptionParser::NeedlessArgument, rest.first if rest.any?
        raise OptionParser::MissingArgument, "--config" unless found[:config]
        found
      end

      def parse(queue, found:)
        while (arg = queue.shift)
          state = step(arg, queue: queue, found: found)
          return state if state
        end
        queue
      end

      def step(arg, queue:, found:)
        return :help if arg == "--help"
        return stop(arg, queue: queue) unless active_option?(arg)
        consume(arg, queue: queue, found: found)
        nil
      end

      def active_option?(arg) = arg != "--" && arg.start_with?("-") && arg != "-"
      def stop(arg, queue:) = arg == "--" ? queue : queue.unshift(arg)

      def consume(arg, queue:, found:)
        flag, inline = arg.split("=", 2)
        raise OptionParser::InvalidOption, arg unless FLAGS.include?(flag)
        value = inline.nil? ? queue.shift : inline
        raise OptionParser::MissingArgument, flag if value.nil?
        assign(found, flag: flag, value: value)
      end

      def assign(found, flag:, value:)
        return found[:planner] << value if flag == "--planner"
        return found[:timeout] = parse_int(flag: flag, value: value) if flag == "--timeout"
        found[VALUE_FLAGS.fetch(flag)] = value
      end

      def parse_int(flag:, value:)
        Integer(value)
      rescue ArgumentError
        raise OptionParser::InvalidArgument, "#{flag} #{value}"
      end

      def usage
        OptionParser.new do |parser|
          VALUE_FLAGS.each_key { |flag| parser.on("#{flag} VALUE") }
          parser.on("--timeout SECONDS", Integer)
          parser.on("--planner ARG")
        end.to_s
      end
    end
  end
end
