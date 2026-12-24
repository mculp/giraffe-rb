# frozen_string_literal: true

module ControlPlanContext
  Coordinator = Data.define(:calls) do
    def validate_plan!(implementation, test_plan:) = calls << [implementation, test_plan]
  end

  Run = Data.define(:coordinator, :workflow, :config)

  Services = Data.define(:review_app)

  class Context
    attr_reader :run, :puts, :checkpoints, :inputs

    def initialize(run, output:)
      @run, @output = run, output
      @puts, @checkpoints = [], {}
    end

    def services = Services.new(review_app: nil)
    def artifact(family) = {"family" => family}
    def put(family, content:) = puts << family
    def checkpoint(key, value:) = checkpoints[key] = value
    def record_requirements(rows) = checkpoints["requirements"] = Giraffe::Requirements.bound(rows)
    def finish = nil

    def ask(_role, inputs:)
      @inputs = inputs
      yield output
    end

    private

    attr_reader :output
  end

  module Fixtures
    private

    def save(settings, output:)
      run = Run.new(coordinator: Coordinator.new([]), workflow: settings && {"settings" => settings}, config: {"screen_checks" => []})
      context = Context.new(run, output: output)
      [run, context, content_error(context)]
    end

    def content_error(context)
      Giraffe::Steps::Plan.new.call(context)
      nil
    rescue PrGraph::ContentError => error
      error
    end

    def output(text) = {"implementation_plan" => {"steps" => [{"intent" => text}]}, "test_plan" => {"coverage" => []}, "ui" => false}

    def plan_inputs(settings)
      _, context = save(settings, output: output("## Rollback\nrevert"))
      context.inputs
    end
  end

  class ToolContext
    ToolRun = Data.define(:workflow, :config) do
      def state = {"config" => config}
    end

    ToolGit = Object.new
    def ToolGit.read_only(_worktree) = yield

    ToolChecks = Object.new
    def ToolChecks.run_tool(_worktree, tool:) = {"status" => "ok", "outputs" => {"pass" => false, "regressed" => ["lib/a.rb"]}}

    TOOL = {"version" => "1", "argv" => ["check"], "inputs" => [], "outputs" => %w[pass regressed],
            "capabilities" => {"network" => false, "writes" => false},
            "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 1024}}.freeze

    attr_reader :requirements

    def run
      ToolRun.new(workflow: {"settings" => {"PLAN" => {"tools" => ["Gate"]}}}, config: {"workflow_tools" => {"Gate" => TOOL}})
    end

    def git = ToolGit
    def checks = ToolChecks
    def worktree = "/tmp"
    def record_requirements(rows) = @requirements = rows
  end
end
