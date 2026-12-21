# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/project_stack_retarget_helpers"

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

  def test_second_tick_returns_nothing_and_makes_no_further_calls
    stack = delivered_stack
    client = fake(1 => merged_pr("main"), 2 => open_pr(stack.branch(1)), 3 => open_pr("main"))
    PUBS.delete(stack.runs.last)
    tick(stack.project, client: client)
    assert_equal [[], 0], idle_tick(stack.project, client: client)
  end

  private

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
