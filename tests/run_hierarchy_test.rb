# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "securerandom"
require_relative "../lib/giraffe/control"

class RunHierarchyTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("giraffe hierarchy ")
    @base = Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => @dir, "runs_dir" => File.join(@dir, "runs"), "github_repo" => "example/app",
      "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"]
    )
  end

  def teardown = FileUtils.remove_entry(@dir)

  def config(**changes) = Giraffe::Config.new(@base.merge(changes.transform_keys(&:to_s)))

  def start(**hierarchy)
    Giraffe::Run.start(config, {"id" => "GIR-1", "title" => "t"}, deferred: true, **hierarchy).state
  end

  def test_limit_defaults
    c = config
    assert_equal 2, c["max_active_milestones"]
    assert_equal 2, c["max_active_issues"]
    assert_nil c["per_milestone_cap"]
  end

  def test_limits_accept_positive_integers_and_nil_cap
    c = config(max_active_milestones: 5, max_active_issues: 1, per_milestone_cap: 3)
    assert_equal [5, 1, 3], c.data.values_at("max_active_milestones", "max_active_issues", "per_milestone_cap")
    assert_nil config(per_milestone_cap: nil)["per_milestone_cap"]
  end

  def test_limits_reject_invalid_values
    [0, -1, 1.5, "2", true].each do |bad|
      %w[max_active_milestones max_active_issues per_milestone_cap].each do |key|
        assert_raises(Giraffe::Error, "#{key}=#{bad.inspect}") { config(key => bad) }
      end
    end
    assert_raises(Giraffe::Error) { config(max_active_milestones: nil) }
    assert_raises(Giraffe::Error) { config(max_active_issues: nil) }
  end

  def test_config_without_limit_keys_stays_readable
    legacy = @base.reject { |key, _| %w[max_active_milestones max_active_issues per_milestone_cap].include?(key) }
    assert Giraffe::Config.new(legacy, resolved: true)
  end

  def test_ignored_checks_accepts_check_names_and_rejects_invalid_values
    assert_equal [], config["ignored_checks"]
    assert_equal ["Vercel"], config(ignored_checks: ["Vercel"])["ignored_checks"]
    [nil, "Vercel", [""], ["Bad\nName"]].each do |bad|
      assert_raises(Giraffe::Error, bad.inspect) { config(ignored_checks: bad) }
    end
    legacy = @base.reject { |key, _| key == "ignored_checks" }
    assert Giraffe::Config.new(legacy, resolved: true)
  end

  def test_single_ticket_run_state_has_no_hierarchy_fields
    state = start
    %w[kind parent_run_id children].each { |key| refute_includes state.keys, key }
  end

  def test_project_milestone_and_issue_kinds
    parent = SecureRandom.uuid
    child = SecureRandom.uuid
    state = start(kind: "milestone", parent_run_id: parent,
                  children: {"GIR-2" => {child_run_id: child, request_id: "req-1", outcome: %w[verified draft_pr]}})
    assert_equal "milestone", state["kind"]
    assert_equal parent, state["parent_run_id"]
    assert_equal({"GIR-2" => {"child_run_id" => child, "request_id" => "req-1", "outcome" => %w[verified draft_pr]}}, state["children"])
    assert_equal "project", start(kind: "project")["kind"]
    assert_equal({}, start(kind: "project")["children"])
  end

  def test_unrecorded_outcome_is_nil
    state = start(kind: "project", children: {"M1" => {"child_run_id" => SecureRandom.uuid, "request_id" => "r"}})
    assert_nil state["children"]["M1"]["outcome"]
  end

  def test_rejects_invalid_hierarchy
    id = SecureRandom.uuid
    assert_raises(Giraffe::Error) { start(kind: "epic") }
    assert_raises(Giraffe::Error) { start(kind: "issue", parent_run_id: "../x") }
    assert_raises(Giraffe::Error) { start(kind: "project", parent_run_id: id) }
    assert_raises(Giraffe::Error) { start(kind: "project", children: {"M1" => {child_run_id: "/tmp/run"}}) }
    assert_raises(Giraffe::Error) { start(kind: "project", children: {"M1" => {child_run_id: id, request_id: "/tmp/x"}}) }
    assert_raises(Giraffe::Error) { start(kind: "project", children: {"M1" => {child_run_id: id, outcome: ["/Users/me/pr"]}}) }
    assert_raises(Giraffe::Error) { start(kind: "project", children: {"M1" => {child_run_id: id, path: "/tmp"}}) }
    assert_raises(Giraffe::Error) { start(kind: "project", children: {"/tmp/M1" => {child_run_id: id}}) }
  end

  def test_stored_hierarchy_has_no_host_paths
    state = start(kind: "project", children: {"M1" => {child_run_id: SecureRandom.uuid, request_id: "r1", outcome: ["merged"]}})
    refute_match(%r{/|\\}, JSON.generate(state["children"]).gsub(%r{\\/}, ""))
  end
end
