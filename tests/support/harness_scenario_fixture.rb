# frozen_string_literal: true

module HarnessScenarioFixture
  include HarnessConstants
  include HarnessDoubles

  private def config(**overrides)
    settings, context = read_overrides(overrides)
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(scenario_settings).merge(context).merge(settings))
  end

  private def scenario_settings
    {"store" => "local", "repo" => repo, "runs_dir" => File.join(tmp, "runs"),
     "github_repo" => "example/app", "base" => "origin/main", "sandbox_checks" => false,
     "checks" => [[RbConfig.ruby, "-e", "abort 'wrong greeting' unless File.read('app.rb').include?('fixed')"]],
     "spec_command" => [RbConfig.ruby, "{spec}"], "runner" => "scripted", "workflow" => {"finish" => "PUBLISH"}}
  end

  private def read_overrides(overrides)
    overrides = overrides.transform_keys(&:to_s)
    # SQLite reads no context, and a config naming one is refused.
    context = overrides["backend"] == "sqlite" ? {} : {"context" => "+test/runs"}
    [overrides, context]
  end

  private def ticket = {"id" => "DEMO-1", "title" => "Show the requested greeting", "description" => "Show fixed and preserve existing inputs."}

  private def clauses = %w[outcome:greeting constraint:input]

  private def triage
    {"questions" => [], "summary" => "A requested greeting change", "ui" => false, "bug" => false, "outcome_register" => {
      "why" => "People need the requested greeting.", "actors" => [{"id" => "actor:user", "situation" => "A person reading a greeting."}],
      "positive_postconditions" => [{"id" => clauses[0], "statement" => "People see the requested greeting."}],
      "negative_face" => [{"id" => clauses[1], "statement" => "Existing input remains readable."}], "declared_gaps" => []}}
  end

  private def script
    {"triage" => [triage], "investigate" => Array.new(3) { {"questions" => [], "summary" => "Greeting is in app.rb", "findings" => []} },
     "plan" => [plan_response], "build" => [build_response], "review" => [{"questions" => [], "summary" => "No blocking findings", "findings" => []}],
     "audit" => [audit_response], "pr_body" => [pull_request_response]}
  end

  private def plan_response
    {"questions" => [], "ui" => false, "implementation_plan" => {"steps" => [greeting_step]},
     "test_plan" => {"coverage" => clauses.map { |id| {"outcome_id" => id, "status" => "planned", "planned_node" => "VERIFY", "strategy" => "Execute the greeting check"} }}}
  end

  private def greeting_step
    {"id" => "greeting", "classification" => "CONFORM", "intent" => "Change greeting and preserve input behavior",
     "outcome_ids" => clauses, "evidence" => [{"role" => "existing_pattern", "kind" => "codebase", "ref" => "app.rb:1", "claim" => "Greeting is emitted here"}]}
  end

  private def build_response
    {"output" => {"questions" => [], "summary" => "Updated greeting"}, "writes" => {"app.rb" => "puts 'fixed'\n"}}
  end

  private def audit_response
    {"questions" => [], "clauses" => clauses.map { |id| {"clause_id" => id, "verdict" => "met", "evidence" => [{"ref" => "app.rb:1", "note" => "Executed checks pass"}]} },
     "missed" => [], "screens" => []}
  end

  private def pull_request_response
    {"questions" => [], "title" => "Show requested greeting", "body" => "## Description\nChanges greeting.\n\n## Notes\nExecutable checks passed."}
  end

  private def start(**overrides) = Giraffe::Run.start(config(**overrides), ticket: ticket)

  # INVESTIGATE is skipped unless something asks for it. Naming its model asks without changing the workflow.
  private def investigating = {models: {"investigate" => "haiku"}}

  private def execute(run, data: script, **kwargs)
    @runner = data.is_a?(Giraffe::Runners::Scripted) ? data : Giraffe::Runners::Scripted.new(data)
    Giraffe::Harness.new(run, runner: runner, github: github, **kwargs).run
  end

  private def workflow_node(kind, before:, **fields)
    {"id" => "w-#{kind}", "kind" => kind, "name" => kind.capitalize, "before" => before,
     "after" => []}.merge(fields.transform_keys(&:to_s))
  end

  # What each call to a role was shown, apart from its instructions.
  private def inputs_of_calls_to(role) = calls_to(role).map { |call| JSON.parse(call[:prompt].lines.last).fetch("inputs") }

  private def copy(value) = Marshal.load(Marshal.dump(value))

  private def calls_to(role) = runner.calls.select { |call| call[:step] == role }
end
