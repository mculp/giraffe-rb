# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe"
require_relative "../lib/giraffe/project/stack_retargeter"

# Exercises StackRetargeter against a fake project and fake PR client.
class ProjectStackRetargeterUnitTest < Minitest::Test
  Child = Struct.new(:config, :pub) do
    def coordinator = self
    def recorded_view(**) = {"publication" => pub}
  end

  class FakeProject
    attr_reader :state, :config

    def initialize(config, children)
      @config = config
      @state = {"children" => children, "runtime" => {}}
    end

    def reload! = self
    def lock = yield
    def checkpoint_entry(section, key:, value:) = (state["runtime"][section] ||= {}).store(key, value)
  end

  class FakeClient
    attr_reader :views, :edits
    attr_accessor :fail_edit

    def initialize(prs) = (@prs, @views, @edits = prs, [], [])

    def view(_repo, number) = (@views << number) && @prs.fetch(number).dup

    def edit_base(repo, number, base:)
      raise Giraffe::Error, "boom ghp_#{'a' * 36}" if fail_edit
      @edits << [repo, number, base]
      @prs.fetch(number)["baseRefName"] = base
    end
  end

  ISSUES = [{"id" => "A"}, {"id" => "B"}, {"id" => "C"}].freeze

  def setup
    @dir = Dir.mktmpdir
    @children = {"A" => {"child_run_id" => "r1"}, "B" => {"child_run_id" => "r2"}, "C" => {"child_run_id" => "r3"}}
    @project = FakeProject.new({"github_repo" => "example/app", "runs_dir" => @dir, "branch_prefix" => nil}, @children)
    @children.each_value { |rec| Dir.mkdir(File.join(@dir, rec["child_run_id"])) && File.write(File.join(@dir, rec["child_run_id"], "run.jsonl"), "") }
  end

  def teardown = FileUtils.remove_entry(@dir)

  def pr(state, base) = {"state" => state, "baseRefName" => base, "headRefOid" => "x"}

  PUBS = {"r1" => {"number" => 1, "repository" => "Example/App", "base_ref" => "main"},
          "r2" => {"number" => 2, "repository" => "example/app", "base_ref" => "giraffe/r1"},
          "r3" => {"number" => 3, "base_ref" => "giraffe/r2"}}.freeze

  def retarget(client)
    pubs = PUBS
    Giraffe::Run.stub(:load, ->(path) { Child.new({}, pubs.fetch(File.basename(File.dirname(path)))) }) do
      Giraffe::Project::StackRetargeter.new(@project, pr_client: client).call(ISSUES)
    end
  end

  def test_multi_hop_retargets_straight_to_main_then_is_idempotent
    client = FakeClient.new(1 => pr("MERGED", "main"), 2 => pr("MERGED", "giraffe/r1"), 3 => pr("OPEN", "giraffe/r2"))
    out = retarget(client)

    assert_equal [[3, "giraffe/r2", "main"]], out["retargeted"].map { |r| r.values_at("pr", "from", "to") }
    assert_equal [["example/app", 3, "main"]], client.edits
    assert_equal({"pr" => 3, "from" => "giraffe/r2", "to" => "main"}, @project.state["runtime"]["stack_retargets"]["C"])
  end

  def test_out_of_order_targets_nearest_open_ancestor
    client = FakeClient.new(1 => pr("OPEN", "main"), 2 => pr("MERGED", "giraffe/r1"), 3 => pr("OPEN", "giraffe/r2"))

    assert_equal "giraffe/r1", retarget(client)["retargeted"].last["to"]
  end

  def test_error_is_redacted_and_not_checkpointed
    client = FakeClient.new(1 => pr("MERGED", "main"), 2 => pr("OPEN", "giraffe/r1"), 3 => pr("OPEN", "main"))
    client.fail_edit = true; out = retarget(client)

    assert_equal [], out["retargeted"]
    assert_equal "boom [REDACTED]", out["retarget_errors"].first["error"]
    assert_nil @project.state["runtime"]["stack_retargets"]
  end

  def test_closed_downstream_and_blank_repo_make_no_edit
    client = FakeClient.new(1 => pr("MERGED", "main"), 2 => pr("CLOSED", "giraffe/r1"), 3 => pr("OPEN", "main"))
    assert_equal [], retarget(client)["retargeted"]
    assert_empty client.edits
    @project.config["github_repo"] = ""
    assert_equal({"retargeted" => []}, retarget(client))
  end
end
