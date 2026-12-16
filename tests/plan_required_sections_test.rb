# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe"
require_relative "../lib/giraffe/steps/plan"
require_relative "support/control_plan_context"

class PlanRequiredSectionsTest < Minitest::Test
  include ControlPlanContext::Fixtures
  def test_missing_section_is_reported_and_blocks
    run, context, error = save({"PLAN" => {"required_sections" => ["data-change apply and undo", "Rollback"]}}, output: output("Add notes\n## Rollback\nrevert it"))
    assert_match(/lacks the required section data-change apply and undo/, error.message)
    assert_equal 1, run.coordinator.calls.size
    assert_empty context.puts
    assert_missing_section_results(context)
  end

  private def assert_missing_section_results(context)
    expected = [{"section" => "data-change apply and undo", "status" => "unmet"}, {"section" => "Rollback", "status" => "pass"}]
    assert_equal expected, context.checkpoints["plan_required_sections"]["results"]
  end

  def test_plan_with_every_section_passes
    _run, context, error = save({"PLAN" => {"required_sections" => ["Rollback"]}}, output: output("Includes\nROLLBACK:\nrevert"))
    assert_nil error
    assert_equal %w[implementation_plan test_plan], context.puts
    assert context.checkpoints["plan_required_sections"]["complete"]
  end

  def test_passing_mention_in_a_sentence_is_not_a_section
    _run, _context, error = save({"PLAN" => {"required_sections" => ["Rollback"]}}, output: output("We will not discuss rollback here, test_rollback exists"))
    assert_match(/lacks the required section Rollback/, error.message)
  end

  def test_field_named_for_the_section_counts
    plan = {"implementation_plan" => {"rollback" => "revert"}, "test_plan" => {"coverage" => []}, "ui" => false}
    _run, _context, error = save({"PLAN" => {"required_sections" => ["Rollback"]}}, output: plan)
    assert_nil error
  end

  def test_requirements_list_says_which_were_met_and_why
    _run, context, = save({"PLAN" => {"required_sections" => ["data-change apply and undo"]}}, output: output("nothing"))
    rows = context.checkpoints["requirements"]
    assert_equal %w[met unmet], rows.map { |row| row["status"] }
    refute Giraffe::Requirements.passed?(rows)
    assert_match(/Not found as a heading/, rows.last["reason"])
  end

  def test_missing_output_is_blocked_and_recorded
    _run, context, error = save(nil, output: {"test_plan" => {}, "ui" => false})
    assert_match(/missing implementation_plan/, error.message)
    assert_equal ["unmet"], context.checkpoints["requirements"].map { |row| row["status"] }
    assert_empty context.puts
  end

  def test_requirements_are_bounded_and_empty_never_passes
    rows = Giraffe::Requirements.bound(Array.new(60) { Giraffe::Requirements.row("r", met: true, reason: "x" * 900) })
    assert_equal Giraffe::Requirements::MAX_ROWS, rows.size
    assert_operator rows.first["reason"].bytesize, :<=, Giraffe::Requirements::MAX_TEXT
    assert_equal "blocked", Giraffe::Requirements.outcome([])
  end

  def test_non_latin_heading_is_not_stripped_to_empty_match
    _run, _context, error = save({"PLAN" => {"required_sections" => ["ロールバック"]}}, output: output("## デプロイ\n手順"))
    assert_match(/lacks the required section ロールバック/, error.message)
    _run, _context, error = save({"PLAN" => {"required_sections" => ["ロールバック"]}}, output: output("## ロールバック\n手順"))
    assert_nil error
  end

  def test_symbol_only_required_section_matches_exact_symbol_only
    _run, _context, error = save({"PLAN" => {"required_sections" => ["💡"]}}, output: output("## 🚀\nLaunch"))
    assert_match(/lacks the required section 💡/, error.message)
    _run, _context, error = save({"PLAN" => {"required_sections" => ["💡"]}}, output: output("## 💡\nIdea"))
    assert_nil error
  end

  def test_step_tool_exiting_zero_with_pass_false_blocks_and_records_unmet_requirement
    context = ControlPlanContext::ToolContext.new
    error = assert_raises(Giraffe::Error) { Giraffe::Workflows::StepTools.new(context: context, node: "PLAN").run }
    assert_match(/PLAN tool Gate/, error.message)
    assert_equal ["unmet"], context.requirements.map { |row| row["status"] }
  end

  def test_default_workflow_records_nothing_extra
    _run, context, error = save(nil, output: output("anything"))
    assert_nil error
    refute context.checkpoints.key?("plan_required_sections")
  end

  def test_plan_passes_declared_options_only_when_configured
    inputs = plan_inputs({"PLAN" => {"required_sections" => ["Rollback"], "output_format" => "detailed"}})
    assert_equal ["Rollback"], inputs["required_sections"]
    assert_equal "detailed", inputs["output_format"]
    assert_default_plan_inputs
  end

  private def assert_default_plan_inputs
    inputs = plan_inputs({})
    refute inputs.key?("required_sections")
    refute inputs.key?("output_format")
  end
end
