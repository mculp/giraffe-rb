# frozen_string_literal: true

require_relative "support/harness_fixture"

# Whether a compiled plan runs INVESTIGATE: off unless the workflow or the configuration asks for it.
class InlineResearchPlanTest < Minitest::Test
  include HarnessFixture

  SKIP = Giraffe::Workflows::InlineResearch::SKIP
  Invalid = Giraffe::Workflows::Invalid
  ON = {"settings" => {"INVESTIGATE" => {"enabled" => true}}}.freeze
  OFF = {"settings" => {"INVESTIGATE" => {"enabled" => false}}}.freeze
  KNOWN = {"node" => "INVESTIGATE", "reason" => "Known area"}.freeze

  def test_the_default_plan_skips_investigate_and_keeps_its_place_in_the_graph
    plan = compile
    assert_equal [[SKIP], true], [plan["skips"], plan["steps"].include?("INVESTIGATE")]
    assert_equal compile(ON).values_at("steps", "dependencies"), plan.values_at("steps", "dependencies")
  end

  def test_each_way_of_asking_runs_the_stage
    asks = [{"enabled" => true}, {"prompt" => "Look at the queue."}, {"model" => "sonnet"}, {"budget" => 1.0}].map { |options| {"settings" => {"INVESTIGATE" => options}} }
    (asks + [{"nodes" => [notes]}]).each { |workflow| assert_nil compile(workflow)["skips"], workflow.inspect }
    assert_nil compile(**investigating)["skips"]
  end

  def test_settings_that_say_nothing_about_the_stage_leave_it_off
    [{"settings" => {"PLAN" => {"prompt" => "Be brief."}}}, {"settings" => {"INVESTIGATE" => {}}}, {"nodes" => [notes.merge("before" => "PLAN")]},
     {"edges" => [{"from" => "INVESTIGATE", "to" => "WORKTREE"}]}].each { |workflow| assert_equal [SKIP], compile(workflow)["skips"], workflow.inspect }
    assert_equal [SKIP], compile(models: {"plan" => "sonnet"})["skips"]
  end

  def test_turning_the_stage_off_or_dropping_it_wins_over_every_way_of_asking
    assert_equal [SKIP], compile(OFF.merge("nodes" => [notes]), **investigating)["skips"]
    assert_equal [KNOWN], compile(ON.merge("skips" => [KNOWN]), **investigating)["skips"]
    removed = compile({"removed" => ["INVESTIGATE"]}, **investigating)
    assert_equal [nil, false], [removed["skips"], removed["steps"].include?("INVESTIGATE")]
  end

  def test_the_built_in_workflow_runs_the_stage_where_the_repository_workflow_ends
    plan = library.resolve("giraffe-deep-investigate")
    assert_equal [nil, "PUBLISH", {"enabled" => true}], [plan["skips"], plan["finish"], plan.dig("settings", "INVESTIGATE")]
  end

  def test_no_workflow_runs_a_stage_the_repository_drops_and_all_of_them_still_compile
    [{"removed" => ["INVESTIGATE"]}, {"skips" => [KNOWN]}].each do |workflow|
      plans = [child_of({"parent" => "giraffe-deep-investigate"}, own: {}, repository: workflow), *built_ins.map { |id| library(workflow).resolve(id) }]
      assert plans.none? { |plan| runs?(plan) }, workflow.inspect
    end
  end

  def test_a_repository_that_declines_the_stage_still_lets_a_workflow_ask_for_it
    assert_equal [false, true, true], ["default", *built_ins].map { |id| runs?(library(OFF).resolve(id)) }
  end

  def test_a_child_owns_the_skip_it_writes_when_its_parent_only_has_the_engines
    assert_equal({"INVESTIGATE" => "own"}, child_of({}, own: {"skips" => [KNOWN]}).dig("origins", "skips"))
    assert_equal({"INVESTIGATE" => "inherited"}, child_of({"skips" => [KNOWN]}, own: {}).dig("origins", "skips"))
  end

  def test_adopting_a_pull_request_runs_the_stage
    assert_nil library.resolve("adopt-pr")["skips"]
  end

  def test_a_child_can_ask_for_the_stage_its_parent_left_off_and_keeps_one_it_runs
    assert_nil child_of({}, own: ON)["skips"]
    assert_equal [SKIP], child_of({}, own: {})["skips"]
    assert_nil child_of(ON, own: {})["skips"]
  end

  def test_a_child_cannot_decline_the_stage_its_parent_runs
    assert_match(/INVESTIGATE enabled cannot be weakened/, assert_raises(Invalid) { child_of(ON, own: OFF) }.message)
    asked = {"settings" => {"INVESTIGATE" => {"prompt" => "Look at the queue."}}}
    assert_match(/INVESTIGATE is inherited from the parent workflow and cannot be skipped/, assert_raises(Invalid) { child_of(asked, own: OFF) }.message)
  end

  def test_saving_a_compiled_plan_again_changes_nothing
    [{}, ON, OFF, {"skips" => [KNOWN]}].each do |workflow|
      plan = compile(workflow)
      form = workflow.merge(plan.slice("skips"))
      assert_equal plan.except("digest", "config_digest", "revision"), compile(form).except("digest", "config_digest", "revision"), workflow.inspect
    end
  end

  def test_the_catalog_tells_an_editor_which_skips_the_engine_adds
    assert_equal [SKIP.merge("requested" => false)], library.index.dig("catalog", "default_skips")
    assert_equal [SKIP.merge("requested" => true)], library(**investigating).index.dig("catalog", "default_skips")
    assert_equal [SKIP], compile(OFF, **investigating)["skips"]
  end

  private

  def notes = workflow_node("custom", before: "INVESTIGATE", prompt: "Read this first.")

  def library(workflow = {}, **extra)
    Giraffe::Workflows::Library.new(config(workflow: {"finish" => "PUBLISH"}.merge(workflow), **extra))
  end

  def compile(workflow = {}, **extra) = library(workflow, **extra).resolve

  def built_ins = %w[giraffe-deep-investigate adopt-pr]
  def runs?(plan) = plan["steps"].include?("INVESTIGATE") && plan.fetch("skips", []).none? { |skip| skip["node"] == "INVESTIGATE" }

  def child_of(parent, own:, repository: {})
    base = Giraffe::Workflows::Compiler::BASE.merge("finish" => "PUBLISH", "version" => 0)
    forms = {"team" => base.merge("id" => "team", "name" => "Team", "scope" => "project").merge(parent),
             "mine" => base.merge("id" => "mine", "name" => "Mine", "scope" => "personal", "parent" => "team").merge(own)}
    Giraffe::Workflows::Compiler.new(config: config(workflow: {"finish" => "PUBLISH"}.merge(repository)), templates: forms).compile("mine")
  end
end

# What a run does with that choice, on real repositories with only the model scripted.
class InlineResearchRunTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  PERSPECTIVES = %w[ticket prior_art codebase].freeze
  VERIFICATION = %w[checks ac_audit spec_audit].freeze

  def test_by_default_plan_researches_the_repository_and_no_investigation_call_is_made
    run = start
    execute(run, data: script.except("investigate"))
    assert_equal [0, 1, "draft_pr"], [calls_to("investigate").size, calls_to("plan").size, run.state["status"]]
    refute inputs_of_calls_to("plan").first.key?("investigation")
  end

  def test_the_graph_shows_the_skip_and_its_reason_before_and_after_the_run_reaches_it
    run, shown = start(workflow: workflow({})), ["skipped", "PLAN researches the repository itself"]
    assert_equal shown, graph_skip(run)
    execute(run)
    assert_equal shown, graph_skip(run)
  end

  def test_the_prompts_leave_research_to_plan_and_default_to_one_step
    execute(start(workflow: workflow({})))
    plan, triage_prompt = %w[plan triage].map { |role| calls_to(role).first[:prompt] }
    ["one cohesive step with id `S1`", "research it here before planning"].each { |text| assert_includes plan, text }
    assert_includes triage_prompt, "leave research to PLAN"
  end

  def test_every_opt_in_makes_all_three_calls_and_hands_plan_their_report
    opt_ins.each do |label, overrides|
      execute(start(**overrides), data: script.merge("custom" => [{"questions" => [], "summary" => "Read"}]))
      assert_equal PERSPECTIVES, inputs_of_calls_to("investigate").map { |inputs| inputs["perspective"] }, label
      assert_equal PERSPECTIVES, inputs_of_calls_to("plan").first.dig("investigation", "reports").keys, label
    end
  end

  def test_a_run_pinned_before_the_default_changed_still_investigates
    settings = config(workflow: workflow({}))
    plan = settings.pinned["workflow_snapshot"].except("skips", "digest")
    run = Giraffe::Run.start(settings.pinned(plan.merge("digest" => Giraffe::Workflows::Contract.digest(plan))), ticket: ticket)
    execute(run)
    assert_equal [3, "planned"], [calls_to("investigate").size, run.state["status"]]
  end

  def test_a_stopped_run_resumes_from_its_ledger_without_repeating_a_call
    run = start
    assert_raises(Giraffe::Error) { execute(run, data: script.merge("build" => [])) }
    assert_equal [1, 1], [calls_to("triage").size, calls_to("plan").size]
    execute(run, data: script.except("triage", "investigate", "plan"))
    assert_equal ["draft_pr", 0, 0, 0], [run.state["status"], *%w[triage investigate plan].map { |role| calls_to(role).size }]
  end

  def test_verification_keeps_every_gate_with_and_without_the_stage
    [{}, investigating].each do |overrides|
      run = start(**overrides, workflow: {"finish" => "VERIFY"})
      execute(run)
      assert_equal [1, 1, []], [calls_to("review").size, calls_to("audit").size, VERIFICATION - verification_of(run).keys]
    end
  end

  private

  # Ends at PLAN, the last step the choice could affect.
  def workflow(extra) = {"finish" => "PLAN"}.merge(extra)

  def opt_ins
    notes = workflow_node("custom", before: "INVESTIGATE", prompt: "Read this first.")
    {"enabled" => {workflow: workflow("settings" => {"INVESTIGATE" => {"enabled" => true}})},
     "prompt" => {workflow: workflow("settings" => {"INVESTIGATE" => {"prompt" => "Look at the queue."}})},
     "model" => investigating.merge(workflow: workflow({})), "node" => {workflow: workflow("nodes" => [notes])}}
  end

  def graph_skip(run)
    row = Giraffe::GraphView.new(run).snapshot["nodes"].find { |node| node["id"] == "INVESTIGATE" }
    [row["run_state"], row.dig("skip", "reason")]
  end
end
