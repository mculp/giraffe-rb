# frozen_string_literal: true

require "optparse"
require_relative "../errors"

module Giraffe
  module Eval
    # The command line, as a hash.
    class Options
      ROOT = File.expand_path("../../..", __dir__)
      FLAGS = {"--suite PATH" => [:suite, String], "--arm-a ARM" => [:arm_a, String], "--arm-b ARM" => [:arm_b, String],
               "--tasks IDS" => [:tasks, Array], "--out-dir PATH" => [:out_dir, String], "--repo PATH" => [:repo, String],
               "--max-cost-usd USD" => [:max_cost_usd, Float], "--timeout SEC" => [:timeout, Integer]}.freeze
      DEFAULTS = {suite: File.join(ROOT, "evals", "ab_suite.json"), repo: ROOT, max_cost_usd: 20.0, dry_run: false, sandbox: true}.freeze
      USAGE = "usage: eval_bench.rb --arm-a ARM --arm-b ARM [options]"

      def self.parse(argv) = new.parse(argv)

      def initialize = @options = DEFAULTS.dup

      def parse(argv)
        rest = parser.parse(argv)
        check!(rest)
        options
      rescue OptionParser::ParseError => e
        raise Error, e.message
      end

      private

      attr_reader :options

      def parser
        OptionParser.new(USAGE) do |spec|
          FLAGS.each { |flag, (key, type)| spec.on(flag, type) { |value| options[key] = value } }
          switches(spec)
        end
      end

      def switches(spec)
        spec.on("--dry-run", "Verify the pins and arms without a model call") { options[:dry_run] = true }
        spec.on("--unsandboxed-grading", "Run the grade tests without the macOS sandbox") { options[:sandbox] = false }
      end

      def check!(rest)
        raise Error, "unexpected argument(s): #{rest.join(' ')}" if rest.any?
        raise Error, "--arm-a and --arm-b are required" unless options[:arm_a] && options[:arm_b]
        raise Error, "--max-cost-usd and --timeout must be positive" unless [options[:max_cost_usd], options[:timeout]].compact.all?(&:positive?)
      end
    end
  end
end
