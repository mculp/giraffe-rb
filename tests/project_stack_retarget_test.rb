# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "minitest/mock"
require_relative "support/project_presets_helpers"
require_relative "../lib/giraffe/project/stack_pr_client"
require_relative "../lib/giraffe/workflows/promotion"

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

  def assert_untouched(stack, client:, out:)
    assert_equal [[], []], [out["retargeted"], client.edits]
    assert_nil stack.project.reload!.state.dig("runtime", "stack_retargets", "ISS-2")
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

  def test_unpromotable_draft_pr_run_is_moved = assert_moved_for("draft_pr")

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

# Verifies a draft PR that can still be promoted to Done keeps the base its promoted run will check.
class ProjectStackRetargetPromotionTest < Minitest::Test
  include ProjectStackRetargetHelpers

  def test_promotable_draft_pr_run_is_skipped_and_reported
    stack, client = promotable_fixture
    out = tick(stack.project, client: client)
    assert_match(/skipped: child run is draft_pr/, out.fetch("retarget_errors").first["error"])
    assert_untouched(stack, client: client, out: out)
  end

  def test_draft_pr_promoted_after_a_tick_keeps_its_base_until_delivered
    stack, client = promoted_after_tick
    assert_untouched(stack, client: client, out: tick(stack.project, client: client))
    child_run(stack.runs[1]).update(status: "delivered")
    assert_equal [[2, stack.branch(1), "main"]], moves(tick(stack.project, client: client))
  end

  private

  def promoted_after_tick
    stack, client = promotable_fixture
    tick(stack.project, client: client)
    assert_equal "accepted", promote(stack.runs[1])["status"]
    [stack, client]
  end

  # The open PR 2 belongs to a finished draft-PR workflow run, so it can still be promoted to Done.
  def promotable_fixture
    stack = delivered_stack
    stack.runs[1] = draft_pr_child(stack.project, node: "ISS-2", onto: stack.branch(1))
    publish(stack.runs[1], number: 2, base: stack.branch(1))
    [stack, fake(1 => merged_pr("main"), 2 => open_pr(stack.branch(1)), 3 => open_pr("main"))]
  end

  def draft_pr_child(project, node:, onto:)
    config = Giraffe::Config.new(base.merge("pr_base" => onto))
    pinned = config.pinned(Giraffe::Workflows::Library.new(config).resolve("giraffe-draft-pr"))
    child = Giraffe::Run.start(pinned, ticket: {"id" => node, "title" => "Draft", "description" => "Draft PR child"})
    child.update(status: "draft_pr")
    adopt(project.reload!, node: node, run_id: child.id)
  end

  def adopt(project, node:, run_id:)
    children = project.state["children"]
    project.update(children: children.merge(node => children[node].merge("child_run_id" => run_id)))
    run_id
  end

  def promote(run_id)
    with_publications { Giraffe::Workflows::Promotion.promote!(Giraffe::Run.load(child_run(run_id).path), actor: "test", request_id: "promote-1") }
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

  def test_merged_sibling_live_base_overrides_stale_recorded_base
    stack = delivered_stack
    client = fake(1 => open_pr("main"), 2 => merged_pr("release"), 3 => open_pr(stack.branch(2)))
    assert_equal [[3, stack.branch(2), "release"]], moves(tick(stack.project, client: client))
    assert_equal [["example/app", 3, "release"]], client.edits
  end

  def test_manually_retargeted_downstream_pr_is_left_alone
    stack = delivered_stack
    client = fake(1 => merged_pr("main"), 2 => open_pr("release"), 3 => open_pr("main"))
    assert_untouched(stack, client: client, out: tick(stack.project, client: client))
  end

  def test_downstream_pr_already_on_merged_intermediate_ancestor_moves_to_main
    stack = delivered_stack
    client = fake(1 => merged_pr("main"), 2 => merged_pr(stack.branch(1)), 3 => open_pr(stack.branch(1)))
    assert_equal [[3, stack.branch(1), "main"]], moves(tick(stack.project, client: client))
    assert_equal [["example/app", 3, "main"]], client.edits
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
    assert_equal [%w[gh pr view 1 --repo example/app --json state,baseRefName,headRefOid,headRefName,isCrossRepository], %w[gh pr edit 2 --repo example/app --base main]], runner.commands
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

# Only the GitHub responses and publication metadata are fixtures. All refs, worktrees and pushes are real.
module ProjectStackOrigin
  include ProjectStackRetargetHelpers

  private

  attr_reader :project, :client, :upstream, :child, :old_base, :published_head, :origin, :checkout, :grandchild, :merge_kind

  def build_stack(merge: :squash, third: false)
    configure_origin
    @merge_kind, @project = merge, start_project("giraffe-project-stack", data: stack_data(third)).last
    publish_branches
    publish_third if third == :published
    land(merge)
  end

  def stack_data(third) = third ? sample_project : sample_project.merge("issues" => sample_issues.first(2))

  def configure_origin
    @origin = File.join(dir, "origin.git")
    git("init", "-q", "--bare", "-b", "main", origin)
    git("remote", "add", "origin", origin)
    {"user.name" => "Test", "user.email" => "test@example.test", "commit.gpgsign" => "false", "rebase.updateRefs" => "true"}.each { |k, v| git("config", k, v) }
    git_in(origin, "config", "core.logAllRefUpdates", "true")
  end

  def publish_branches
    PUBS.clear
    @upstream, @old_base = publish_branch(1)
    advance(project)
    @child, @published_head = publish_branch(2)
    @client = fake(1 => merged_pr("main"), 2 => open_pr(upstream).merge("headRefName" => child, "headRefOid" => published_head, "isCrossRepository" => false))
  end

  def publish_third
    advance(project)
    @grandchild, head = publish_branch(3)
    client.prs[3] = open_pr(child).merge("headRefName" => grandchild, "headRefOid" => head, "isCrossRepository" => false)
  end

  def publish_branch(number)
    run = child_run(spawned.last.last)
    branch = "giraffe/#{run.id}"
    git("checkout", "-q", "-b", branch)
    head = commit_issue(number)
    record_publication(run, number: number, head: head).then { [branch, head] }
  end

  def commit_issue(number)
    write_commit("one", file: "first") if number == 1
    write_commit("shared change", file: "common") if number == 2 && merge_kind == :redundant
    return write_commit("issue 3", file: "third") if number == 3
    write_commit("issue #{number}")
  end

  def write_commit(text, file: "shared")
    File.write(File.join(repo, file), "#{text}\n")
    git("add", file)
    git("commit", "-q", "-m", text)
    git("rev-parse", "HEAD").strip
  end

  def record_publication(run, number:, head:)
    run.checkpoint("base_sha", value: run.config["base"])
    run.update(status: "delivered")
    publish(run.id, number: number, base: run.config["pr_base"])
    PUBS.fetch(run.id)["head_sha"] = head
  end

  def land(merge)
    git("checkout", "-q", "main")
    merge == :regular ? git("merge", "--no-ff", "-m", "merge", upstream) : squash
    write_commit("incompatible upstream edit") if merge == :conflict
    git("push", "-q", "origin", "main", child, *Array(grandchild))
    preserve_checkout
  end

  def squash
    git("merge", "--squash", upstream)
    git("commit", "-q", "-m", "squash")
    write_commit("shared change", file: "common") if merge_kind == :redundant
  end

  def preserve_checkout
    git("checkout", "-q", child)
    File.write(File.join(repo, "shared"), "operator work\n")
    @checkout = checkout_state
  end

  def checkout_state
    [git("worktree", "list", "--porcelain"), git("status", "--porcelain"), git("diff"), git("rev-parse", child)]
  end

  def tip = git_in(origin, "rev-parse", child).strip
  def changes = git_in(origin, "reflog", "show", "--format=%H", child).lines.map(&:strip)
  def checkpoint = project.reload!.state.dig("runtime", "stack_rebases", "ISS-2")
  def reconcile = tick(project, client: client)

  def assert_isolated
    assert_equal checkout, checkout_state
    assert_equal 1, git("worktree", "list", "--porcelain").lines.grep(/^worktree /).size
  end
end

class ProjectStackRebaseTest < Minitest::Test
  include ProjectStackOrigin

  def test_merge_retargets_without_rewriting_the_child
    build_stack(merge: :regular)
    assert_equal [[2, upstream, "main"]], moves(reconcile)
    assert_equal [published_head], changes
    assert_nil checkpoint
    assert_isolated
  end

  def test_squash_replays_only_the_child_and_another_tick_does_nothing
    build_stack
    assert_equal [[2, upstream, "main"]], moves(reconcile)
    assert_child_only
    assert_idempotent
    assert_isolated
  end

  def test_the_next_child_starts_from_the_rebased_tip_in_the_same_tick
    build_stack(third: true)
    assert_equal ["ISS-3"], reconcile.fetch("launched").map { |launch| launch["node"] }
    refute_equal published_head, tip
    assert_equal [tip, child], spawned.last.values_at(2, 3)
  end

  def test_automatic_github_retarget_still_rebases_but_does_not_edit
    build_stack
    client.prs[2]["baseRefName"] = "main"
    assert_equal [[], []], [reconcile["retargeted"], client.edits]
    assert_child_only
    assert_idempotent
  end

  def test_failed_base_edit_retries_only_the_edit
    build_stack
    client.failing = [2]
    assert_equal 2, reconcile.fetch("retarget_errors").first["pr"]
    assert_child_only
    retry_edit
  end

  def test_lost_push_confirmation_is_recovered_from_the_remote_head
    build_stack
    prepared = reject_first_push
    git("push", "--force-with-lease=refs/heads/#{child}:#{published_head}", "origin", "#{prepared}:refs/heads/#{child}")
    retry_edit
    assert_child_only
  end

  def test_rejected_push_can_retry_the_prepared_candidate
    build_stack
    prepared = reject_first_push
    assert_equal [[2, upstream, "main"]], moves(reconcile)
    assert_equal [prepared, published_head], changes
    assert_child_only
  end

  def test_conflict_can_recover_after_main_changes
    build_stack(merge: :conflict)
    assert_equal "rebase_conflicts", reconcile.dig("retarget_errors", 0, "code")
    repair_main
    assert_equal [[2, upstream, "main"]], moves(reconcile)
    assert_child_only
  end

  private

  def repair_main
    repaired = git("commit-tree", "main^^{tree}", "-p", "main", "-m", "restore compatible content").strip
    git("push", "origin", "#{repaired}:refs/heads/main")
  end

  def reject_first_push
    git_in(origin, "config", "receive.denyNonFastForwards", "true")
    assert_equal 2, reconcile.fetch("retarget_errors").first["pr"]
    assert_equal ["prepared", published_head, []], [checkpoint["state"], tip, client.edits]
    git_in(origin, "config", "receive.denyNonFastForwards", "false")
    checkpoint.fetch("head_sha")
  end

  def assert_child_only
    assert_equal ["issue 2"], git_in(origin, "log", "--format=%s", "main..#{child}").lines.map(&:strip)
    assert_equal "shared", git_in(origin, "diff", "--name-only", "main...#{child}").strip
    assert_equal git_in(origin, "rev-parse", "main"), git_in(origin, "rev-parse", "#{child}^")
    assert_equal ["pushed", tip, old_base, published_head], checkpoint.values_at("state", "head_sha", "old_base_sha", "old_head_sha")
  end

  def assert_idempotent
    original = [tip, published_head]
    revision = project.reload!.state["revision"]
    assert_equal [[], [], original], [reconcile["retargeted"], client.views.drop(2), changes]
    assert_equal revision, project.reload!.state["revision"]
  end

  def retry_edit
    client.prs[2]["headRefOid"] = tip
    client.failing = []
    assert_equal [[2, upstream, "main"]], moves(reconcile)
    assert_equal [client.prs[2]["headRefOid"], published_head], changes
    assert_isolated
  end
end

class ProjectStackRebaseSafetyTest < Minitest::Test
  include ProjectStackOrigin

  def test_conflict_aborts_and_blocks_new_launches_without_repeating_the_rebase
    build_stack(merge: :conflict, third: true)
    first = reconcile
    assert_equal ["waiting for ISS-2 to retarget"], first.dig("waiting_on", "ISS-3")
    assert_conflict(first)
    assert_refused
  end

  def test_changed_remote_is_refused_even_when_github_still_reports_the_old_head
    build_stack
    human = write_commit("human update")
    git("push", "-q", "origin", child)
    assert_stale
    assert_equal [human, published_head], changes
  end

  def test_changed_github_head_is_refused_even_when_git_still_has_the_expected_commit
    build_stack
    client.prs[2]["headRefOid"] = old_base
    assert_stale
    assert_refused
  end

  def test_a_fork_or_an_unexpected_branch_cannot_receive_an_origin_push
    build_stack
    assert_untrusted("isCrossRepository" => true)
    assert_untrusted("headRefName" => "main", "isCrossRepository" => false)
    assert_refused
  end

  def test_an_active_child_is_deferred_even_when_github_already_edited_the_base
    build_stack
    client.prs[2]["baseRefName"] = "main"
    child_run(spawned.last.last).update(status: "running")
    assert_match(/child run is running/, reconcile.dig("retarget_errors", 0, "error"))
    assert_refused
  end

  def test_explicit_lease_rejects_a_concurrent_push_even_after_a_background_fetch
    build_stack
    human = write_commit("concurrent update")
    git("push", "-q", "origin", child)
    assert_raises(Giraffe::Error) { Giraffe::Project::StackRebaseGit.new(repo).push(child, head: old_base, expected: published_head) }
    assert_equal human, tip
  end

  private

  def assert_untrusted(fields)
    client.prs[2].merge!(fields)
    assert_match(/cannot verify/, reconcile.dig("retarget_errors", 0, "error"))
  end

  def assert_stale
    assert_equal "stale_remote_head", reconcile.dig("retarget_errors", 0, "code")
    assert_empty client.edits
    assert_nil checkpoint
  end

  def assert_conflict(first)
    assert_equal ["ISS-2", 2, upstream, "main", "rebase_conflicts"], first.fetch("retarget_errors").first.values_at("issue", "pr", "from", "to", "code")
    assert_equal "conflict", checkpoint["state"]
    revision = project.state["revision"]
    assert_equal first, reconcile
    assert_equal revision, project.reload!.state["revision"]
  end

  def assert_refused
    assert_equal [published_head], changes
    assert_empty client.edits
    assert_nil project.reload!.state.dig("runtime", "stack_retargets", "ISS-2")
    assert_isolated
  end
end

class ProjectStackRebaseHistoryTest < Minitest::Test
  include ProjectStackOrigin

  def test_already_published_descendants_follow_the_rewritten_branch_without_a_base_edit
    build_stack(third: :published)
    assert_equal [[2, upstream, "main"]], moves(reconcile)
    assert_equal [["example/app", 2, "main"]], client.edits
    assert_descendant
    assert_isolated
  end

  def test_unfinished_descendant_follows_the_new_tip_only_after_delivery
    build_stack(third: :published)
    run = child_run(spawned.last.last)
    defer_third(run)
    assert_equal [], moves(reconcile)
    assert_descendant
  end

  def test_a_second_squash_uses_the_previously_rewritten_range
    build_stack(third: :published)
    squash_middle_after_replay
    assert_equal [[3, child, "main"]], moves(reconcile)
    assert_equal "issue 3", git_in(origin, "log", "--format=%s", "main..#{grandchild}").strip
    assert_equal git_in(origin, "rev-parse", "main"), git_in(origin, "rev-parse", "#{grandchild}^")
  end

  def test_a_human_update_to_the_rewritten_parent_blocks_a_deferred_replay
    build_stack(third: :published)
    defer_third(child_run(spawned.last.last))
    advance_branch(child, parent: tip)
    assert_equal "stale_remote_head", reconcile.dig("retarget_errors", 0, "code")
    assert_equal client.prs[3]["headRefOid"], git_in(origin, "rev-parse", grandchild).strip
  end

  def test_a_redundant_commit_is_kept_alongside_remaining_child_work
    build_stack(merge: :redundant)
    assert_equal [[2, upstream, "main"]], moves(reconcile)
    assert_equal ["issue 2", "shared change"], git_in(origin, "log", "--format=%s", "main..#{child}").lines.map(&:strip)
    assert_equal "shared", git_in(origin, "diff", "--name-only", "main...#{child}").strip
    assert_isolated
  end

  def test_an_executable_checkout_hook_is_neither_invoked_nor_a_blocker
    build_stack
    marker = install_checkout_hook
    assert_equal [[2, upstream, "main"]], moves(reconcile)
    refute File.exist?(marker)
    assert_isolated
  end

  private

  def squash_middle_after_replay
    reconcile
    client.prs[3]["headRefOid"] = git_in(origin, "rev-parse", grandchild).strip
    client.merge!(2)
    advance_branch("main", parent: "main")
  end

  def advance_branch(branch, parent:)
    sha = git("commit-tree", "#{tip}^{tree}", "-p", parent, "-m", "advance #{branch}").strip
    git("push", "origin", "#{sha}:refs/heads/#{branch}")
  end

  def assert_descendant
    assert_equal tip, git_in(origin, "rev-parse", "#{grandchild}^").strip
    assert_equal "issue 3", git_in(origin, "log", "--format=%s", "#{child}..#{grandchild}").strip
    assert_equal "third", git_in(origin, "diff", "--name-only", "#{child}...#{grandchild}").strip
    assert_no_repeat
  end

  def assert_no_repeat
    revision = project.reload!.state["revision"]
    assert_equal [[], nil], reconcile.values_at("retargeted", "retarget_errors")
    assert_equal revision, project.reload!.state["revision"]
    assert_equal 2, git_in(origin, "reflog", "show", "--format=%H", grandchild).lines.size
  end

  def defer_third(run)
    run.update(status: "paused")
    assert_match(/child run is paused/, reconcile.dig("retarget_errors", 0, "error"))
    assert_equal client.prs[3]["headRefOid"], git_in(origin, "rev-parse", grandchild).strip
    run.update(status: "delivered")
  end

  def install_checkout_hook
    hook = File.join(repo, ".git", "hooks", "post-checkout")
    git("config", "core.hooksPath", File.dirname(hook))
    File.write(hook, "#!/bin/sh\ntouch \"$0.ran\"\nexit 1\n", perm: 0o755)
    "#{hook}.ran"
  end
end
