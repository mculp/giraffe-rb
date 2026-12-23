# frozen_string_literal: true

require_relative "budget"
require_relative "dry_run"
require_relative "grader"
require_relative "row"
require_relative "scorecard"
require_relative "trial"

module Giraffe
  module Eval
    # Runs the selected tasks under both arms, A then B for each task, so a spent budget still leaves pairs.
    class Bench
      def initialize(plan, source:, io: $stdout, grader: Grader.new(source, sandbox: plan.sandbox))
        @plan, @source, @io, @grader = plan, source, io, grader
        @budget = Budget.new(plan.max_cost_usd)
      end

      # Returns whether the bench did what was asked: every pin verified, or every trial recorded.
      def call
        plan.arms.values.each { |arm| plan.tasks.each { |task| validate(arm, task: task) } }
        data = plan.dry_run ? dry : live
        Scorecard.write(data, out_dir: plan.out_dir)
        data.fetch("verified", true)
      end

      private

      attr_reader :plan, :source, :io, :budget, :grader

      def scorecard = Scorecard.new(plan.header)
      def dry
        ready
        scorecard.dry(DryRun.new(source, grader: grader).call(plan.tasks))
      end
      def live = scorecard.live(plan.tasks.flat_map { |task| plan.arms.map { |side, arm| trial(task, seat: [side, arm]) } })

      def validate(arm, task:)
        places = Workspace.new(root: plan.out_dir, repo: source.root, runs_dir: File.join(plan.out_dir, "runs"))
        arm.validate!(TrialSettings.new(task, workspace: places).to_h(budget: task.max_cost_usd))
      end

      def trial(task, seat:)
        allowance = budget.allowance(task)
        return skipped(task, seat: seat) unless allowance
        ready
        run_trial(task, seat: seat, allowance: allowance)
      end

      def run_trial(task, seat:, allowance:)
        io.puts("[eval_bench] #{task.id} #{seat.first}=#{seat.last.name}")
        row = runner.call(task, seat: seat, allowance: allowance)
        budget.charge(row.cost_usd)
        row.tap { io.puts("[eval_bench] #{task.id} #{row.side}: passed=#{row.passed} status=#{row.status} cost=$#{row.cost_usd}") }
      end

      def skipped(task, seat:) = Row.build(task_id: task.id, side: seat.first, arm: seat.last.name, status: "skipped_budget")
      def runner = @runner ||= Trial.new(source, grader: grader, out_dir: plan.out_dir, timeout: plan.timeout)
      # Asked only once something is about to be graded: a bench the cap leaves nothing to run still reports.
      def ready = @ready ||= grader.ready! || true
    end
  end
end
