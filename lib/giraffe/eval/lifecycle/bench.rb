# frozen_string_literal: true

require_relative "../arm"
require_relative "../../ordered_pool"
require_relative "books"
require_relative "first_version"
require_relative "giraffe_arm"
require_relative "limits"
require_relative "plain_arm"
require_relative "rehearsal"
require_relative "repair"
require_relative "scenario_check"
require_relative "scorecard"
require_relative "seat"
require_relative "trial"

module Giraffe
  module Eval
    module Lifecycle
      # Every ticket under every arm, as many times as asked. The arms of one ticket start before the next ticket does, so a
      # spent budget still leaves pairs.
      class Bench
        # A rehearsal has no model to wait for, so nothing else waits either.
        PACES = {"live" => Forge::LIVE, "rehearse" => Forge::Pace.new(ci: 0, review: 0)}.freeze
        WAITS = {"live" => {}, "rehearse" => {"poll_seconds" => 1, "bot_review_timeout" => 40}}.freeze
        UNSANDBOXED = {"sandbox_checks" => false, "build_sandbox" => "off"}.freeze
        # Claude can take a ticket for a bug report. Then the change owes a test that fails without it, and a script's has none.
        SCRIPTED = {"workflow" => {"finish" => "DONE", "skips" => [{"node" => "REPRODUCE", "reason" => "A script writes the first version of the change."}]}}.freeze

        def initialize(options, out_dir:, io: $stdout)
          @options, @out_dir, @io = options, out_dir, io
          @scenarios = Scenario.select(options[:tickets])
          @books = Books.new(out_dir, cap: options[:max_cost_usd]) if options[:mode] == "live"
        end

        # Whether the bench did what was asked: every ticket is sound, or every trial was graded.
        def call = options[:mode] == "verify" ? verify : compare

        private

        attr_reader :options, :out_dir, :io, :scenarios, :books

        def verify
          checker = ScenarioCheck.new(sandbox: options[:sandbox])
          rows = OrderedPool.map(scenarios, limit: options[:jobs]) { |scenario| checker.call(scenario).tap { |row| io.puts("#{row['verified'] ? 'ok    ' : 'broken'} #{scenario.id}") } }
          rows.all? { |row| row["verified"] }
        end

        def compare
          rows = OrderedPool.map(seats.each_with_index.to_a, limit: options[:jobs]) { |seat, turn| report(seat, row: row(seat, turn: turn)) }
          scorecard = Scorecard.new(rows, arms: names, scenarios: scenarios).tap { |card| card.write(out_dir) }
          io.puts("", scorecard.markdown, "Scorecards: #{out_dir}/scorecard.{json,md}")
          io.puts("Spent: $#{books.spent} of $#{options[:max_cost_usd]}") unless rehearsing?
          rows.all? { |row| Summary::OUTCOMES.include?(row["outcome"]) }
        end

        def rehearsing? = options[:mode] == "rehearse"
        def choices = {"a" => options[:arm_a], "b" => (options[:arm_b] unless rehearsing?)}.compact
        # A repair is a contest of its own, so no row of it passes for a row of the other one.
        def names = options[:repair] ? choices.transform_values { |choice| "#{choice}, repair" } : choices

        def seats
          arms = choices.to_h { |side, choice| [side, build(Arm.resolve(choice))] }
          (1..options[:rounds]).to_a.product(scenarios, arms.keys).map do |round, scenario, side|
            Seat.new(scenario: scenario, side: side, label: names[side], arm: arms[side], round: round)
          end
        end

        # A trial puts its own claude command first on the PATH. A script answers there, and it shows an arm's shell the trial's
        # gh, so an arm cannot go around it.
        def build(arm)
          default = arm.overrides.fetch("runner", "claude") == "claude" && !arm.overrides.key?("claude_bin")
          raise Error, "#{arm.name} has to run the claude command that is first on the PATH, without a runner or claude_bin of its own" unless default
          arm.vanilla? ? plain(arm) : giraffe(arm)
        end

        def plain(arm)
          raise Error, "#{arm.name} cannot be rehearsed" if rehearsing?
          options[:repair] ? Repair.new(PlainArm.new(arm, ask: PlainArm::TAKE_OVER), opener: FirstVersion) : PlainArm.new(arm)
        end

        def giraffe(arm)
          giraffe = GiraffeArm.new(arm, extra: WAITS.fetch(options[:mode]).merge(options[:sandbox] ? {} : UNSANDBOXED, options[:repair] ? SCRIPTED : {}))
          giraffe = Repair.new(giraffe, opener: Understudy) if options[:repair]
          rehearsing? ? Rehearsal.new(giraffe) : giraffe
        end

        def row(seat, turn:) = rehearsing? ? attempt(seat) : books.row(seat, allowance: limits.budget, turn: turn) { attempt(seat) }
        def attempt(seat) = trial.call(seat, limits: limits)
        def trial = Trial.new(out_dir: out_dir, sandbox: options[:sandbox], pace: PACES.fetch(options[:mode]))
        def limits = Limits.new(budget: options[:trial_cost_usd], timeout: options[:timeout])
        def report(seat, row:) = row.tap { io.puts("#{seat.name}: #{Scorecard::WORDS.fetch(row['outcome'])} (#{["$#{row['cost_usd'].round(2)}", *("#{row['minutes']} min" if row['minutes'])].join(', ')})") }
      end
    end
  end
end
