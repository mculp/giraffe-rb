# frozen_string_literal: true

require "optparse"
require_relative "../../errors"

module Giraffe
  module Eval
    module Lifecycle
      # The command line, as a hash.
      class Options
        FLAGS = {"--arm-a ARM" => [:arm_a, String, "A Giraffe preset or config file"],
                 "--arm-b ARM" => [:arm_b, String, "What it is compared with, a plain Claude preset by default"],
                 "--tickets IDS" => [:tickets, Array, "Only these tickets, separated by commas"],
                 "--rounds N" => [:rounds, Integer, "How often each arm takes each ticket"],
                 "--jobs N" => [:jobs, Integer, "How many trials run side by side"],
                 "--max-cost-usd USD" => [:max_cost_usd, Float, "The most a live bench may spend, with what --out-dir says was spent before. A live run needs it"],
                 "--trial-cost-usd USD" => [:trial_cost_usd, Float, "The most one trial may spend"],
                 "--timeout SEC" => [:timeout, Integer, "How long one trial may take"],
                 "--out-dir PATH" => [:out_dir, String, "Where the scorecard goes. A live bench that was stopped goes on from there"]}.freeze
        SWITCHES = {"--verify" => [:mode, "verify", "Check the tickets themselves. Calls no model"],
                    "--rehearse" => [:mode, "rehearse", "Run arm A with scripted answers. Calls no model"],
                    "--repair" => [:repair, true, "Start both arms at an open pull request that has the ticket's mistakes in it"],
                    "--unsandboxed" => [:sandbox, false, "Run checks without the macOS sandbox"]}.freeze
        DEFAULTS = {arm_a: "sonnet56-high", arm_b: "vanilla-sonnet56-high", tickets: ["all"], rounds: 1, jobs: 2, max_cost_usd: nil, trial_cost_usd: 3.0,
                    timeout: 3600, out_dir: nil, mode: "live", repair: false, sandbox: true}.freeze

        def self.parse(argv) = new.parse(argv)

        def initialize
          @options = DEFAULTS.dup
        end

        def parse(argv)
          check!(parser.parse(argv))
          options
        rescue OptionParser::ParseError => e
          raise Error, e.message
        end

        private

        attr_reader :options

        def parser
          OptionParser.new("usage: lifecycle_bench.rb [options]") do |spec|
            FLAGS.each { |flag, (key, type, help)| spec.on(flag, type, help) { |value| options[key] = value } }
            SWITCHES.each { |flag, (key, value, help)| spec.on(flag, help) { options[key] = value } }
          end
        end

        def check!(rest)
          raise Error, "unexpected argument(s): #{rest.join(' ')}" if rest.any?
          numbers = options.values_at(:rounds, :jobs, :max_cost_usd, :trial_cost_usd, :timeout).compact
          raise Error, "every number must be above 0" unless numbers.all?(&:positive?)
          check_live! if options[:mode] == "live"
          raise Error, "--verify runs no arm, so --repair does nothing there" if options[:mode] == "verify" && options[:repair]
        end

        def check_live!
          raise Error, "a live run spends real money: say how much it may spend with --max-cost-usd" unless options[:max_cost_usd]
          raise Error, "--arm-a and --arm-b are the same" if options[:arm_a] == options[:arm_b]
        end
      end
    end
  end
end
