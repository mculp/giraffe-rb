# frozen_string_literal: true

require "fileutils"
require_relative "chrome/desk"
require_relative "forge"
require_relative "giraffe_arm"
require_relative "readiness"
require_relative "stage"

module Giraffe
  module Eval
    module Lifecycle
      # One arm taking one ticket to a pull request that a person can review, graded before its directory goes.
      class Trial
        # What a person finds when they open the pull request, by whether it is ready and whether the arm said so.
        OUTCOMES = {[true, true] => "ready", [true, false] => "unsure", [false, true] => "false_ready", [false, false] => "stopped"}.freeze
        # What Claude says when it cannot be reached at all. A trial that ends so says nothing about its arm.
        OUTAGE = %r{usage limit|(?:hit|reached) your .*limit|credit balance|run /login|OAuth token|overloaded|API Error: (?:429|5\d\d|Connection|Request timed out)}i

        def initialize(out_dir:, sandbox:, pace:)
          @out_dir, @sandbox, @pace = out_dir, sandbox, pace
        end

        # A trial that breaks is a row of its own, and the others still run. Its spend is unknown, so all of it counts.
        def call(seat, limits:)
          Stage.open(seat.scenario) { |stage| Chrome::Desk.new(stage.desk).serve { seat.row.merge(run(seat, stage: stage, limits: limits)) } }
        rescue StandardError => e
          seat.row.merge("outcome" => "void", "error" => "#{e.class}: #{e.message}", "cost_usd" => limits.budget)
        end

        private

        attr_reader :out_dir, :sandbox, :pace

        def run(seat, stage:, limits:)
          checks = Examiner.checks(sandbox, env: stage.env)
          forge = Forge.new(seat.scenario, stage: stage, checks: checks, pace: pace)
          report = forge.serve { timed { seat.arm.call(seat.scenario, stage: stage, limits: limits) } }
          raise Error, "the simulated GitHub broke: #{forge.error}" if forge.error
          report.merge(grade(seat, report: report, stage: stage, checks: checks)).then { |row| row.merge("evidence" => keep(seat, stage: stage, head: row["head"])) }
        end

        # A repair says itself how long it took.
        def timed
          started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          report = yield
          {"minutes" => ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) / 60).round(2), **report}
        end

        def grade(seat, report:, stage:, checks:)
          result = Readiness.new(seat.scenario, stage: stage, checks: checks).call
          state = stage.state.read
          {**result, "outcome" => outcome(report, ready: result["ready"]), "pushes" => state["commits"].size,
           "unsupported" => state["unsupported"], "cost_usd" => (report["settled_usd"] + report["reserved_usd"]).round(8)}
        end

        def outcome(report, ready:) = untried?(report) ? "void" : OUTCOMES.fetch([ready, report["claimed"]])
        def untried?(report) = report["status"] == GiraffeArm::NOT_STARTED || report["error"].to_s.match?(OUTAGE)

        # What the row was made from: the pull request, its diff and the arm's own record. Returns where in the output
        # directory that is.
        def keep(seat, stage:, head:)
          place = unused(File.join("trials", seat.name))
          target = File.join(out_dir, place).tap { |path| FileUtils.mkdir_p(path) }
          File.write(File.join(target, "change.patch"), Gh::Origin.new(stage.origin).diff(stage.base, head: head)) if head
          FileUtils.cp([File.join(stage.github, "state.json"), *seat.arm.evidence(stage)], target)
          place
        end

        # Another arm, or a trial that broke, can have been here before.
        def unused(place) = (1..).lazy.map { |time| [place, *(time if time > 1)].join("-") }.find { |free| !File.exist?(File.join(out_dir, free)) }
      end
    end
  end
end
