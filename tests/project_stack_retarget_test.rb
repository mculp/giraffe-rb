# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "minitest/mock"
require_relative "support/project_presets_helpers"
require_relative "../lib/giraffe/project/stack_pr_client"

# Fixtures for Project Stack retarget tests: a delivered three-PR stack, recorded publications, and a fake PR client.
module ProjectStackRetargetHelpers
  include ProjectPresetsHelpers

  PUBS = {}

  Stack = Struct.new(:project, :runs) do
    def branch(number) = "giraffe/#{runs[number - 1]}"
  end

  FakePublication = Struct.new(:pub) do
    def recorded_view(**) = {"publication" => pub}
  end

  # Records view and edit_base calls and keeps PR state in memory.
  class FakeClient
    attr_reader :views, :edits, :prs
    attr_accessor :failing

    def initialize(prs)
      @prs, @views, @edits, @failing = prs, [], [], []
    end

    def view(*call)
      views << call
      prs.fetch(call.last).dup
    end

    def edit_base(*call, base:)
      raise Giraffe::Error, "gh failed token ghp_#{'a' * 36}" if failing.include?(call.last)
      edits << [*call, base]
      prs.fetch(call.last)["baseRefName"] = base
    end

    def merge!(number) = prs.fetch(number)["state"] = "MERGED"
  end

  # Captures every command a StackPrClient hands to the transport.
  class FakeRunner
    def commands = @commands ||= []

    def capture(*command)
      commands << command
      '{"state":"OPEN"}'
    end
  end

  private

  def fake(prs) = FakeClient.new(prs)

  def open_pr(base) = {"state" => "OPEN", "baseRefName" => base, "headRefOid" => "x"}

  def merged_pr(base) = {"state" => "MERGED", "baseRefName" => base, "headRefOid" => "x"}

  def closed_pr(base) = {"state" => "CLOSED", "baseRefName" => base, "headRefOid" => "x"}

  def moves(out) = out["retargeted"].map { |move| move.values_at("pr", "from", "to") }

  def publish(run_id, number:, base:) = PUBS[run_id] = {"number" => number, "repository" => "example/app", "base_ref" => base}

  def advance(project) = Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick

  def tick(project, client:)
    with_publications { Giraffe::Project::Driver.new(project.reload!, launcher: spawner, pr_client: client).tick }
  end

  def with_publications(&)
    original = Giraffe::Run.method(:load)
    Giraffe::Run.stub(:load, ->(path) { with_recorded_publication(original.call(path)) }, &)
  end

  def with_recorded_publication(run)
    pub = PUBS[run.id]
    run.define_singleton_method(:coordinator) { FakePublication.new(pub) } if pub
    run
  end

  # Launches and delivers ISS-1..3 as a stack, then records one publication per child run.
  def delivered_stack
    PUBS.clear
    _config, project = start_project("giraffe-project-stack")
    3.times { |i| advance(project) && deliver_branch!(child_run(spawned[i].last)) }
    advance(project)
    published(Stack.new(project, spawned.map(&:last)))
  end

  def published(stack)
    stack.runs.each_with_index { |run, i| publish(run, number: i + 1, base: i.zero? ? "main" : stack.branch(i)) }
    stack
  end

  def rebase(run_id, onto:)
    child = child_run(run_id)
    child.update(config: child.state["config"].merge("pr_base" => onto))
  end
end


# Verifies Project Stack retargets open downstream PRs once upstream sibling PRs merge.
class ProjectStackRetargetTest < Minitest::Test
  include ProjectStackRetargetHelpers

  def test_single_hop_retargets_the_open_pr_even_after_the_project_is_delivered
    stack, client, out = single_hop
    assert_equal "delivered", stack.project.reload!.state["status"]
    assert_equal [[2, stack.branch(1), "main"]], moves(out)
    assert_equal [["example/app", 2, "main"]], client.edits
  end

  def test_single_hop_records_a_stack_retargets_checkpoint
    stack, = single_hop
    saved = stack.project.reload!.state.dig("runtime", "stack_retargets", "ISS-2")
    assert_equal({"pr" => 2, "from" => stack.branch(1), "to" => "main"}, saved)
  end

  def test_two_merged_upstream_prs_retarget_the_third_straight_to_main_in_one_edit
    stack = delivered_stack
    client = fake(1 => merged_pr("main"), 2 => merged_pr(stack.branch(1)), 3 => open_pr(stack.branch(2)))
    assert_equal [[3, stack.branch(2), "main"]], moves(tick(stack.project, client: client))
    assert_equal [["example/app", 3, "main"]], client.edits
  end

  def test_out_of_order_merge_targets_the_nearest_open_ancestor_then_main
    stack = delivered_stack
    client = fake(1 => open_pr("main"), 2 => merged_pr(stack.branch(1)), 3 => open_pr(stack.branch(2)))
    assert_equal [[3, stack.branch(2), stack.branch(1)]], moves(tick(stack.project, client: client))
    client.merge!(1)
    assert_equal [[3, stack.branch(1), "main"]], moves(tick(stack.project, client: client))
  end

  def test_delivered_draft_pr_is_moved = assert_moved_for("delivered")

  def test_finished_draft_pr_run_is_moved = assert_moved_for("draft_pr")

  def test_cancelled_published_run_is_moved = assert_moved_for("cancelled")

  def test_running_child_is_skipped_and_reported = assert_skip_reported("running")

  def test_waiting_child_is_skipped_and_reported = assert_skip_reported("waiting")

  def test_paused_child_is_skipped_and_reported = assert_skip_reported("paused")

  def test_failed_child_is_skipped_and_reported = assert_skip_reported("failed")

  def test_skipped_pr_is_moved_once_its_run_finishes
    stack, client = child_fixture("paused")
    tick(stack.project, client: client)
    child_run(stack.runs[1]).update(status: "delivered")
    assert_equal [[2, stack.branch(1), "main"]], moves(tick(stack.project, client: client))
  end

  def test_second_tick_returns_nothing_and_makes_no_further_calls
    stack = delivered_stack
    client = fake(1 => merged_pr("main"), 2 => open_pr(stack.branch(1)), 3 => open_pr("main"))
    PUBS.delete(stack.runs.last)
    tick(stack.project, client: client)
    assert_equal [[], 0], idle_tick(stack.project, client: client)
  end

  private

  # PR 1 merged while the run behind the open PR 2 is in the given status.
  def child_fixture(status)
    stack = delivered_stack
    child_run(stack.runs[1]).update(status: status)
    [stack, fake(1 => merged_pr("main"), 2 => open_pr(stack.branch(1)), 3 => open_pr("main"))]
  end

  def assert_moved_for(status)
    stack, client = child_fixture(status)
    out = tick(stack.project, client: client)
    assert_equal [[2, stack.branch(1), "main"]], moves(out)
    assert_nil out["retarget_errors"]
  end

  def assert_skip_reported(status)
    stack, client = child_fixture(status)
    out = tick(stack.project, client: client)
    assert_equal [[2, stack.branch(1), "main"]], out.fetch("retarget_errors").map { |row| row.values_at("pr", "from", "to") }
    assert_match(/skipped: child run is #{status}/, out["retarget_errors"].first["error"])
    assert_untouched(stack, client: client, out: out)
  end

  def assert_untouched(stack, client:, out:)
    assert_equal [[], []], [out["retargeted"], client.edits]
    assert_nil stack.project.reload!.state.dig("runtime", "stack_retargets", "ISS-2")
  end

  def idle_tick(project, client:)
    calls = client.edits.size + client.views.size
    [tick(project, client: client)["retargeted"], client.edits.size + client.views.size - calls]
  end

  def single_hop
    stack = delivered_stack
    client = fake(1 => merged_pr("main"), 2 => open_pr(stack.branch(1)), 3 => open_pr(stack.branch(2)))
    [stack, client, tick(stack.project, client: client)]
  end
end

# Verifies the no-op, non-open, error, and default client paths of Project Stack retargeting.
class ProjectStackRetargetEdgeTest < Minitest::Test
  include ProjectStackRetargetHelpers

  def test_open_pr_already_on_the_target_base_gets_no_edit_and_is_not_reported
    stack = delivered_stack
    client = fake(1 => merged_pr("main"), 2 => open_pr("main"), 3 => open_pr(stack.branch(2)))
    assert_equal [], tick(stack.project, client: client)["retargeted"]
    assert_empty client.edits
  end

  def test_merged_downstream_pr_gets_no_edit = assert_left_alone(:merged_pr)

  def test_closed_downstream_pr_gets_no_edit = assert_left_alone(:closed_pr)

  def test_missing_github_repo_makes_no_client_calls
    stack, client = single_hop_fixture
    stack.project.update(config: stack.project.state["config"].reject { |key, _| key == "github_repo" })
    assert_equal({"retargeted" => []}, tick(stack.project, client: client).slice("retargeted", "retarget_errors"))
    assert_empty client.views + client.edits
  end

  def test_no_recorded_publication_makes_no_client_calls
    stack, client = single_hop_fixture
    PUBS.clear
    assert_equal [], tick(stack.project, client: client)["retargeted"]
    assert_empty client.views + client.edits
  end

  def test_edit_failure_is_redacted_and_does_not_stop_other_prs
    stack, client = failing_fixture
    out = tick(stack.project, client: client)
    assert_equal [[3, stack.branch(1), "main"]], moves(out)
    assert_equal [2], out["retarget_errors"].map { |error| error["pr"] }
    refute_match(/ghp_/, out["retarget_errors"].first["error"])
  end

  def test_failed_edit_is_not_checkpointed_and_the_next_tick_retries
    stack, client = failing_fixture
    tick(stack.project, client: client)
    assert_nil stack.project.reload!.state.dig("runtime", "stack_retargets", "ISS-2")
    client.failing = []
    assert_equal [[2, stack.branch(1), "main"]], moves(tick(stack.project, client: client))
  end

  def test_default_client_issues_retryable_gh_view_and_edit_commands
    runner = FakeRunner.new
    drive_default_client(runner)
    assert_equal [%w[gh pr view 1 --repo example/app --json state,baseRefName,headRefOid], %w[gh pr edit 2 --repo example/app --base main]], runner.commands
    assert(runner.commands.all? { |argv| PrGraph::GitHub::RetryableCommand.new(argv).retryable? })
  end

  private

  def drive_default_client(runner)
    stack = Giraffe::Project::StackPrClient.new(PrGraph::GitHub::Transport.new(runner, sleeper: ->(_) {}))
    stack.view("example/app", 1)
    stack.edit_base("example/app", 2, base: "main")
  end

  def assert_left_alone(maker)
    stack = delivered_stack
    client = fake(1 => merged_pr("main"), 2 => send(maker, stack.branch(1)), 3 => open_pr("main"))
    assert_equal [], tick(stack.project, client: client)["retargeted"]
    assert_empty client.edits
  end

  def single_hop_fixture
    stack = delivered_stack
    [stack, fake(1 => merged_pr("main"), 2 => open_pr(stack.branch(1)), 3 => open_pr("main"))]
  end

  # PRs 2 and 3 both sit on PR 1's branch; PR 1 merged and the edit of PR 2 fails.
  def failing_fixture
    stack = delivered_stack
    rebase(stack.runs[2], onto: stack.branch(1))
    client = fake(1 => merged_pr("main"), 2 => open_pr(stack.branch(1)), 3 => open_pr(stack.branch(1)))
    client.failing = [2]
    [stack, client]
  end
end
