# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/workflows/admission"

module WorkflowsGraphParityCases
  def self.loop_for(**over)
    {"trigger" => "VERIFY", "target" => "BUILD", "exit" => "checks_pass", "retries" => 2}.merge(over.transform_keys(&:to_s))
  end

  VALID = {
    "plain graph" => {}, "optional stage removed" => {"removed" => ["REPRODUCE"]},
    "several optional stages removed" => {"removed" => %w[INVESTIGATE REPRODUCE]},
    "extra edge between stages" => {"edges" => [{"from" => "TRIAGE", "to" => "PLAN"}]},
    "optional stage skipped with a reason" => {"skips" => [{"node" => "DESC-SYNC", "reason" => "Docs-only change"}]},
    "Validate and Review app removed" => {"removed" => %w[VALIDATE REVIEW-APP]},
    "evidence stage removed" => {"removed" => ["VERIFY"]},
    "evidence stage skipped" => {"skips" => [{"node" => "VERIFY", "reason" => "Not needed"}]},
    "bounded loop from VERIFY" => {"loops" => [loop_for]},
    "bounded loop from PUBLISH" => {"loops" => [loop_for(trigger: "PUBLISH", retries: 5)]},
    "loops from several triggers" => {"loops" => [loop_for, loop_for(trigger: "CI-WATCH")]}
  }.freeze

  INVALID = {
    "ending removed" => {"removed" => ["DONE"]},
    "ending skipped" => {"skips" => [{"node" => "DONE", "reason" => "Not needed"}]},
    "skip without a reason" => {"skips" => [{"node" => "DESC-SYNC", "reason" => " "}]},
    "skip of a stage that is not present" => {"removed" => ["REPRODUCE"], "skips" => [{"node" => "REPRODUCE", "reason" => "Gone"}]},
    "skip of a stage with a node placed before it" => {"skips" => [{"node" => "DESC-SYNC", "reason" => "Not needed"}],
                                                       "nodes" => [{"id" => "w-sign", "name" => "Sign off", "kind" => "approval", "after" => [], "before" => "DESC-SYNC", "prompt" => "Approve?"}]},
    "skip declared twice" => {"skips" => [{"node" => "DESC-SYNC", "reason" => "a"}, {"node" => "DESC-SYNC", "reason" => "b"}]},
    "edge to an unknown stage" => {"edges" => [{"from" => "TRIAGE", "to" => "NOWHERE"}]},
    "edge from a stage to itself" => {"edges" => [{"from" => "PLAN", "to" => "PLAN"}]},
    "undeclared cycle through an edge" => {"edges" => [{"from" => "VERIFY", "to" => "BUILD"}]},
    "duplicate edge" => {"edges" => [{"from" => "TRIAGE", "to" => "PLAN"}] * 2},
    "loop with zero retries" => {"loops" => [loop_for(retries: 0)]},
    "loop with negative retries" => {"loops" => [loop_for(retries: -1)]},
    "loop with non-numeric retries" => {"loops" => [loop_for(retries: "2")]},
    "loop without a retry budget" => {"loops" => [loop_for(retries: nil)]},
    "loop without an exit condition" => {"loops" => [loop_for(exit: "")]},
    "loop that does not return to BUILD" => {"loops" => [loop_for(target: "PLAN")]},
    "loop triggered before BUILD" => {"loops" => [loop_for(trigger: "PLAN")]},
    "loop triggered by DONE" => {"loops" => [loop_for(trigger: "DONE")]},
    "loop on a removed stage" => {"removed" => ["REVIEW-APP"], "loops" => [loop_for(trigger: "REVIEW-APP")]},
    "two loops on one trigger" => {"loops" => [loop_for, loop_for(retries: 3)]}
  }.freeze
end

# One set of valid and invalid graphs, judged by the editor (Library#validate) and by launch admission
# (Validation#plan!, which Admission#enforce runs on the pinned snapshot). The two must always agree.
class WorkflowsGraphParityTest < Minitest::Test
  Invalid = Giraffe::Workflows::Invalid
  VALID = WorkflowsGraphParityCases::VALID
  INVALID = WorkflowsGraphParityCases::INVALID

  def setup
    @dir = Dir.mktmpdir("giraffe parity ")
    @config = build_config
    @library = Giraffe::Workflows::Library.new(config)
  end

  def teardown = FileUtils.remove_entry(dir)

  VALID.each do |name, changes|
    define_method("test_valid_#{name.tr(" ", "_")}_is_accepted_by_editor_and_launch") do
      candidate = form(changes)
      assert editor_accepts?(candidate), "editor refused: #{name}"
      assert launch_accepts?(candidate), "launch refused: #{name}"
      assert launch_accepts?(library.validate(candidate)), "launch refused the pinned plan: #{name}"
    end
  end

  INVALID.each do |name, changes|
    define_method("test_invalid_#{name.tr(" ", "_")}_is_refused_by_editor_and_launch") do
      candidate = form(changes)
      refute editor_accepts?(candidate), "editor accepted: #{name}"
      refute launch_accepts?(candidate), "launch accepted: #{name}"
    end
  end

  def test_a_hand_edited_pinned_plan_cannot_bypass_what_the_editor_refuses
    pinned = library.validate(form({}))
    INVALID.each { |name, changes| refute launch_accepts?(pinned.merge(Marshal.load(Marshal.dump(changes)))), "launch accepted a tampered plan: #{name}" }
  end

  # A child of a non-default parent must be judged on the merged graph, exactly like a child of the default.
  def test_a_child_of_a_saved_parent_gets_the_same_graph_verdicts
    library.save(form({}).merge("id" => "base", "name" => "Base", "scope" => "repository"), expected: library.index["revision"])
    kept, free = VALID.partition { |_, changes| changes.key?("removed") || changes.key?("skips") }
    free.each { |name, changes| assert editor_accepts?(child_form(changes)), "editor refused child: #{name}" }
    kept.each { |name, changes| refute editor_accepts?(child_form(changes)), "editor let a child weaken an inherited stage: #{name}" }
    INVALID.each { |name, changes| refute editor_accepts?(child_form(changes)), "editor accepted child: #{name}" }
  end

  def test_refusals_name_the_stage_involved
    assert_includes assert_raises(Invalid) { library.validate(form("removed" => ["DONE"])) }.message, "DONE"
    assert_includes assert_raises(Invalid) { library.validate(form("loops" => [WorkflowsGraphParityCases.loop_for(retries: 0)])) }.message, "VERIFY"
  end

  private

  attr_reader :dir, :config, :library

  def build_config
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => dir, "runs_dir" => File.join(dir, "runs"), "github_repo" => "example/app",
      "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"]))
  end

  def form(changes)
    {"id" => "mine", "name" => "Mine", "scope" => "project", "parent" => "default", "version" => 0,
     "finish" => "DONE", "nodes" => [], "settings" => {}}.merge(Marshal.load(Marshal.dump(changes)))
  end

  def child_form(changes) = form(changes).merge("parent" => "base")

  def editor_accepts?(candidate)
    library.validate(candidate)
    true
  rescue Invalid
    false
  end

  def launch_accepts?(candidate)
    Giraffe::Workflows::Validation.new(config).plan!(candidate)
    true
  rescue Invalid
    false
  end
end
