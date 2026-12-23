# frozen_string_literal: true

require "fileutils"
require_relative "../utf8"

Giraffe::Utf8.configure!
require_relative "bench"
require_relative "options"
require_relative "plan"
require_relative "source"

module Giraffe
  module Eval
    # scripts/eval_bench.rb's one call. Exits 0 when done, 1 when a pin failed verification, 2 when refused.
    class Cli
      def self.call(argv, io: $stdout) = new(io).call(argv)

      def initialize(io) = @io = io

      def call(argv)
        options = Options.parse(argv)
        plan = Plan.from(options)
        report(plan, done: Bench.new(plan, source: Source.new(options[:repo]), io: io).call)
      rescue Error => e
        refuse(e)
      end

      private

      attr_reader :io

      def report(plan, done:)
        io.puts(File.read(File.join(plan.out_dir, "scorecard.md")))
        io.puts("Scorecards: #{plan.out_dir}/scorecard.{json,md}")
        done ? 0 : 1
      end

      def refuse(error)
        warn("eval_bench: #{error.message}")
        2
      end
    end
  end
end
