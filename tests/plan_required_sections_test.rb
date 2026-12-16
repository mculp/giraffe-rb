# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe"
require_relative "../lib/giraffe/steps/plan"

class PlanRequiredSectionsTest < Minitest::Test
  Coordinator = Struct.new(:calls) do
    def validate_plan!(implementation, test_plan:) = calls << [implementation, test_plan]
  end
  Run = Struct.new(:coordinator, :workflow)

  class Context
    attr_reader :run, :puts, :checkpoints

    def initialize(run) = (@run, @puts, @checkpoints = run, [], {})
    def put(family, content:) = @puts << family
    def checkpoint(key, value:) = @checkpoints[key] = value
    def record_requirements(rows) = @checkpoints["requirements"] = Giraffe::Requirements.bound(rows)
  end

  def save(settings, output)
    run = Run.new(Coordinator.new([]), settings && {"settings" => settings})
    context = Context.new(run)
    step = Giraffe::Steps::Plan.new
    step.instance_variable_set(:@context, context)
    step.send(:save, output)
    [run, context]
  rescue PrGraph::ContentError => error
    [run, context, error]
  end

  def output(text) = {"implementation_plan" => {"steps" => [{"intent" => text}]}, "test_plan" => {"coverage" => []}, "ui" => false}

  def test_missing_section_is_reported_and_blocks
    run, context, error = save({"PLAN" => {"required_sections" => ["data-change apply and undo", "Rollback"]}}, output("Add notes\n## Rollback\nrevert it"))
    assert_match(/lacks the required section data-change apply and undo/, error.message)
    assert_equal 1, run.coordinator.calls.size
    assert_empty context.puts
    assert_equal [{"section" => "data-change apply and undo", "status" => "unmet"}, {"section" => "Rollback", "status" => "pass"}],
                 context.checkpoints["plan_required_sections"]["results"]
  end

  def test_plan_with_every_section_passes
    _run, context, error = save({"PLAN" => {"required_sections" => ["Rollback"]}}, output("Includes\nROLLBACK:\nrevert"))
    assert_nil error
    assert_equal %w[implementation_plan test_plan], context.puts
    assert context.checkpoints["plan_required_sections"]["complete"]
  end

  def test_passing_mention_in_a_sentence_is_not_a_section
    _run, _context, error = save({"PLAN" => {"required_sections" => ["Rollback"]}}, output("We will not discuss rollback here, test_rollback exists"))
    assert_match(/lacks the required section Rollback/, error.message)
  end

  def test_field_named_for_the_section_counts
    plan = {"implementation_plan" => {"rollback" => "revert"}, "test_plan" => {"coverage" => []}, "ui" => false}
    _run, _context, error = save({"PLAN" => {"required_sections" => ["Rollback"]}}, plan)
    assert_nil error
  end

  def test_requirements_list_says_which_were_met_and_why
    _run, context, = save({"PLAN" => {"required_sections" => ["data-change apply and undo"]}}, output("nothing"))
    rows = context.checkpoints["requirements"]
    assert_equal %w[met unmet], rows.map { |row| row["status"] }
    refute Giraffe::Requirements.passed?(rows)
    assert_match(/Not found as a heading/, rows.last["reason"])
  end

  def test_missing_output_is_blocked_and_recorded
    _run, context, error = save(nil, {"test_plan" => {}, "ui" => false})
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
    _run, _context, error = save({"PLAN" => {"required_sections" => ["ロールバック"]}}, output("## デプロイ\n手順"))
    assert_match(/lacks the required section ロールバック/, error.message)
    _run, _context, error = save({"PLAN" => {"required_sections" => ["ロールバック"]}}, output("## ロールバック\n手順"))
    assert_nil error
  end

  def test_symbol_only_required_section_matches_exact_symbol_only
    _run, _context, error = save({"PLAN" => {"required_sections" => ["💡"]}}, output("## 🚀\nLaunch"))
    assert_match(/lacks the required section 💡/, error.message)
    _run, _context, error = save({"PLAN" => {"required_sections" => ["💡"]}}, output("## 💡\nIdea"))
    assert_nil error
  end

  def test_step_tool_exiting_zero_with_pass_false_blocks_and_records_unmet_requirement
    tool = {"version" => "1", "argv" => ["check"], "inputs" => [], "outputs" => %w[pass regressed],
            "capabilities" => {"network" => false, "writes" => false},
            "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 1024}}
    config = {"workflow_tools" => {"Gate" => tool}}
    run = Struct.new(:workflow, :config, :state).new({"settings" => {"PLAN" => {"tools" => ["Gate"]}}}, config, {"config" => config})
    recorded = nil
    ctx = Object.new
    ctx.define_singleton_method(:run) { run }
    ctx.define_singleton_method(:worktree) { "/tmp" }
    ctx.define_singleton_method(:git) { Struct.new(:ok).new(true).tap { |g| g.define_singleton_method(:read_only) { |_w, &b| b.call } } }
    ctx.define_singleton_method(:checks) { Object.new.tap { |c| c.define_singleton_method(:run_tool) { |_w, _t| {"status" => "ok", "outputs" => {"pass" => false, "regressed" => ["lib/a.rb"]}} } } }
    ctx.define_singleton_method(:record_requirements) { |rows| recorded = rows }
    error = assert_raises(Giraffe::Error) { Giraffe::Workflows::StepTools.new(context: ctx, node: "PLAN").run }
    assert_match(/PLAN tool Gate/, error.message)
    assert_equal ["unmet"], recorded.map { |row| row["status"] }
  end

  def test_default_workflow_records_nothing_extra
    _run, context, error = save(nil, output("anything"))
    assert_nil error
    refute context.checkpoints.key?("plan_required_sections")
  end

  def test_plan_passes_declared_options_only_when_configured
    run = Struct.new(:coordinator, :workflow, :config).new(Coordinator.new([]), {"settings" => {"PLAN" => {"required_sections" => ["Rollback"], "output_format" => "detailed"}}}, {"screen_checks" => []})
    context = Context.new(run)
    context.define_singleton_method(:artifact) { |name| {"family" => name} }
    step = Giraffe::Steps::Plan.new
    step.instance_variable_set(:@context, context)
    inputs = step.send(:inputs)
    assert_equal ["Rollback"], inputs["required_sections"]
    assert_equal "detailed", inputs["output_format"]
    default_run = Struct.new(:coordinator, :workflow, :config).new(Coordinator.new([]), {"settings" => {}}, {"screen_checks" => []})
    default_ctx = Context.new(default_run)
    default_ctx.define_singleton_method(:artifact) { |name| {"family" => name} }
    step.instance_variable_set(:@context, default_ctx)
    default_inputs = step.send(:inputs)
    refute default_inputs.key?("required_sections")
    refute default_inputs.key?("output_format")
  end
end
