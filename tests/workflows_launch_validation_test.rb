# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/workflows/admission"

class WorkflowsLaunchValidationTest < Minitest::Test
  Validation = Giraffe::Workflows::Validation
  Invalid = Giraffe::Workflows::Invalid

  def setup
    @dir = Dir.mktmpdir("giraffe launch ")
    @config = build_config
    @library = Giraffe::Workflows::Library.new(config)
    @plan = library.resolve
  end

  def teardown = FileUtils.remove_entry(dir)

  def test_a_pinned_plan_the_editor_accepts_is_accepted_at_launch
    Validation.new(config).plan!(library.validate(form))
  end

  # Plans pinned before a stopping point, id or parent were recorded must still launch.
  def test_a_legacy_pinned_plan_without_a_stopping_point_is_accepted
    legacy = {"digest" => "d", "contract" => Giraffe::Workflows::Contract::SIGNATURE, "steps" => ["VERIFY"],
              "nodes" => [{"id" => "w-a", "name" => "A", "kind" => "approval", "prompt" => "ok", "after" => [], "before" => "VERIFY"}]}
    Validation.new(config).plan!(legacy)
  end

  def test_a_stored_plan_with_a_required_stage_removed_is_refused_even_if_its_digest_is_intact
    assert_raises(Invalid) { library.validate(form(removed: ["BUILD"])) }
    assert_raises(Invalid) { Validation.new(config).plan!(plan.merge("removed" => ["BUILD"])) }
  end

  def test_an_unbounded_loop_is_refused_by_both_paths
    loops = [{"trigger" => "VERIFY", "target" => "BUILD", "exit" => "checks_pass", "retries" => 0}]
    assert_raises(Invalid) { library.validate(form(loops: loops)) }
    assert_raises(Invalid) { Validation.new(config).plan!(plan.merge("loops" => loops)) }
  end

  def test_a_saved_edit_changes_future_launches_and_leaves_a_pinned_run_untouched
    library.save(form, expected: library.index["revision"])
    earlier = library.resolve("mine")
    loops = [{"trigger" => "VERIFY", "target" => "BUILD", "exit" => "checks_pass", "retries" => 2}]
    library.save(form(version: 1, name: "Renamed", loops: loops), expected: library.index["revision"])
    assert_saved_edit_isolated(earlier, later: library.resolve("mine"), run_config: config.pinned(earlier), loops: loops)
  end

  private

  attr_reader :dir, :config, :library, :plan

  def build_config
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => dir, "runs_dir" => File.join(dir, "runs"), "github_repo" => "example/app",
      "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"]))
  end

  def form(**changes)
    {"id" => "mine", "name" => "Mine", "scope" => "project", "parent" => "default", "version" => 0,
     "finish" => "DONE", "nodes" => [], "settings" => {}}.merge(changes.transform_keys(&:to_s))
  end

  def assert_saved_edit_isolated(earlier, later:, run_config:, loops:)
    assert_equal ["Mine", 1, nil], earlier.values_at("name", "version", "loops")
    assert_equal ["Renamed", 2, loops], later.values_at("name", "version", "loops")
    refute_equal earlier["digest"], later["digest"]
    assert_equal [earlier, earlier["digest"]], [run_config["workflow_snapshot"], run_config["workflow_snapshot"]["digest"]]
    Giraffe::Workflows::Settings.verify!(run_config["workflow_snapshot"], config: config)
  end
end
