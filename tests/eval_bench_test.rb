# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "stringio"
require "tmpdir"
require_relative "support/eval_bench_fixture"

class EvalBenchSuiteTest < Minitest::Test
  include EvalBenchFixture

  def test_the_shipped_suite_pins_eight_public_tasks
    tasks = Giraffe::Eval::Suite.load(File.join(ROOT, "evals", "ab_suite.json")).tasks
    assert_equal 8, tasks.size
    assert tasks.all? { |task| task.max_cost_usd <= 3.0 && task.timeout_sec <= 900 && task.base_sha != task.solution_sha }
  end

  def test_a_bad_task_row_is_refused_before_anything_runs
    [{"base_sha" => "main"}, {"grade_tests" => ["../escape_test.rb"]}, {"max_cost_usd" => 0}, {"prompt" => " "}].each do |bad|
      assert_raises(Giraffe::Error, bad.inspect) { Giraffe::Eval::Suite.new(suite_data.tap { |data| data["tasks"][0].merge!(bad) }).validate! }
    end
  end

  def test_unknown_task_ids_are_refused
    suite = Giraffe::Eval::Suite.new(suite_data).validate!
    assert_equal ["greet"], suite.select(["all"]).map(&:id)
    assert_raises(Giraffe::Error) { suite.select(["nope"]) }
  end
end

class EvalBenchArmTest < Minitest::Test
  include EvalBenchFixture

  def test_every_preset_compiles_and_stops_after_verify
    Giraffe::Eval::Presets::ALL.each_key do |name|
      arm = Giraffe::Eval::Arm.resolve(name)
      arm.validate!(places)
      assert_equal "VERIFY", arm.settings(places).dig("workflow", "finish"), name
    end
  end

  def test_only_the_arms_that_ask_for_investigate_run_it
    running = Giraffe::Eval::Presets::ALL.keys.select { |name| investigates?(Giraffe::Eval::Arm.resolve(name).settings(places)) }
    assert_equal %w[cheap-research deep-investigate deep-investigate-sonnet56-medium], running
  end

  private def investigates?(settings)
    plan = Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(settings)).pinned["workflow_snapshot"]
    plan["steps"].include?("INVESTIGATE") && plan.fetch("skips", []).none? { |skip| skip["node"] == "INVESTIGATE" }
  end

  def test_claude_effort_presets_pin_their_level
    models = %w[sonnet56-medium sonnet56-high].map { |name| Giraffe::Eval::Arm.resolve(name).settings(places)["model"] }
    assert_equal ["claude-sonnet-5-6[medium]", "claude-sonnet-5-6[high]"], models
    assert_raises(Giraffe::Error) { Giraffe::Eval::Arm.new(name: "x", overrides: {"model" => "sonnet[huge]"}).validate!(places) }
  end

  def test_an_arm_file_cannot_publish_outspend_or_grade_itself
    assert_raises(Giraffe::Error) { Giraffe::Eval::Arm.resolve(arm_file("greedy", overrides: {"run_budget_usd" => 500})) }
    assert_raises(Giraffe::Error) { Giraffe::Eval::Arm.resolve(arm_file("own-checks", overrides: {"checks" => [["true"]]})) }
    assert_raises(Giraffe::Error) { Giraffe::Eval::Arm.resolve(arm_file("screens", overrides: {"screen_checks" => [["true"]]})) }
    arm = Giraffe::Eval::Arm.resolve(arm_file("publisher", overrides: {"workflow" => {"finish" => "DONE"}}))
    assert_equal "VERIFY", arm.settings(places).dig("workflow", "finish")
  end

  def test_a_trials_skip_fits_an_arm_that_has_its_own_or_lacks_the_step
    trials, same, other = [%w[REPRODUCE trial], %w[REPRODUCE arm], %w[INVESTIGATE arm]].map { |node, reason| {"node" => node, "reason" => reason} }
    arms = [{}, {"removed" => ["REPRODUCE"]}, {"skips" => [same]}, {"skips" => [other]}]
    assert_equal [[trials], [], [same], [other, trials]], arms.map { |workflow| skips(workflow, trial: places.merge("workflow" => {"skips" => [trials]})) }
  end

  private def skips(workflow, trial:)
    arm = Giraffe::Eval::Arm.new(name: "x", overrides: {"workflow" => workflow})
    arm.validate!(trial)
    arm.settings(trial).dig("workflow", "skips").to_a
  end
end

class EvalBenchGitTest < Minitest::Test
  include EvalBenchFixture

  def test_the_checkout_is_at_the_pin_without_the_solution_and_leaves_the_source_alone
    before = refs_and_worktrees
    Giraffe::Eval::Workspace.open(source, sha: base_sha) { |workspace| assert_pinned(workspace.repo) }
    assert_equal before, refs_and_worktrees
  end

  private def refs_and_worktrees = git(repo, "for-each-ref") + git(repo, "worktree", "list")

  private def assert_pinned(checkout)
    assert_equal base_sha, git(checkout, "rev-parse", "HEAD")
    refute Giraffe::Eval::Source.new(checkout).commit?(solution_sha)
  end

  def test_the_workspace_is_removed_when_the_trial_raises
    assert_raises(RuntimeError) { Giraffe::Eval::Workspace.open(source, sha: base_sha) { raise "boom" } }
    assert_raises(Giraffe::Error) { Giraffe::Eval::Workspace.open(source, sha: "0" * 40) { flunk } }
    assert_empty leftovers
  end

  def test_dry_run_verifies_red_then_green_and_writes_both_scorecards
    assert_equal 0, bench("--arm-a", "self-review", "--arm-b", "adversarial-review", "--dry-run")
    card = scorecard
    assert_equal ["dry_run", true, "failed", "passed"], [card["mode"], card["verified"], *card["checks"][0].values_at("base_tests", "solution_tests")]
    assert_includes File.read(File.join(out_dir, "scorecard.md")), "Every pin verified"
    assert_empty leftovers
  end

  def test_dry_run_fails_on_a_pin_that_proves_nothing
    data = suite_data.tap { |suite| suite["tasks"][0]["base_sha"] = solution_sha }
    assert_equal 1, bench("--arm-a", "self-review", "--arm-b", "self-review", "--dry-run", suite: write_json("flat.json", data: data))
    refute scorecard.fetch("verified")
  end

  def test_a_spent_cap_skips_the_rest
    assert_equal 0, bench("--arm-a", "self-review", "--arm-b", "adversarial-review", "--max-cost-usd", "0.01")
    assert_equal %w[skipped_budget skipped_budget], scorecard.fetch("rows").map { |row| row["status"] }
    assert_equal "none", scorecard.dig("comparison", "winner")
    assert_includes File.read(File.join(out_dir, "scorecard.md")), "Winner: none"
  end

  def test_a_base_whose_tests_cannot_load_proves_nothing
    assert_equal 1, bench("--arm-a", "self-review", "--arm-b", "self-review", "--dry-run", suite: write_json("load.json", data: unloadable_suite))
    assert_equal "inconclusive", scorecard.dig("checks", 0, "base_tests")
  end

  # The solution's test needs a helper the base lacks, so nothing runs there.
  private def unloadable_suite
    test = "require_relative 'helper'\n#{greeting_test('fixed')}"
    solution = commit(repo, files: {"tests/greeting_test.rb" => test, "tests/helper.rb" => ""})
    suite_data.tap { |data| data["tasks"][0]["solution_sha"] = solution }
  end

  def test_a_bad_command_line_exits_two
    assert_equal 2, capture_refusal { bench("--arm-a", "self-review") }
    assert_equal 2, capture_refusal { bench("--arm-a", "nope", "--arm-b", "self-review") }
  end
end

class EvalBenchGraderTest < Minitest::Test
  include EvalBenchFixture

  def test_a_host_that_cannot_grade_is_refused_before_any_trial
    broken = Object.new.tap { |checks| def checks.run(*, **) = [{"exit_code" => 71}] }
    error = assert_raises(Giraffe::Error) { Giraffe::Eval::Grader.new(source, checks: broken).ready! }
    assert_match(/--unsandboxed-grading/, error.message)
  end

  def test_readiness_is_only_asked_when_something_will_be_graded
    bench = Giraffe::Eval::Bench.new(plan_with_cap("0.01"), source: source, io: StringIO.new, collaborators: {grader: unready})
    assert bench.call
    assert_raises(Giraffe::Error) { Giraffe::Eval::Bench.new(plan_with_cap("5"), source: source, io: StringIO.new, collaborators: {grader: unready}).call }
  end

  private def unready = Object.new.tap { |grader| def grader.ready! = raise(Giraffe::Error, "cannot grade") }

  private def plan_with_cap(cap)
    argv = ["--suite", write_json("suite.json", data: suite_data), "--arm-a", "self-review", "--arm-b", "self-review",
            "--repo", repo, "--out-dir", out_dir, "--max-cost-usd", cap]
    Giraffe::Eval::Plan.from(Giraffe::Eval::Options.parse(argv))
  end

  def test_grading_leaves_the_operators_git_settings_behind
    test = "require 'minitest/autorun'\nclass G < Minitest::Test\n  def test_git = assert_equal('/dev/null', ENV['GIT_CONFIG_GLOBAL'])\nend\n"
    Giraffe::Eval::Workspace.open(source, sha: base_sha) { |workspace| assert_graded(workspace.repo, test: test) }
  end

  private def assert_graded(checkout, test:)
    task = Giraffe::Eval::Suite.new(suite_data.tap { |data| data["tasks"][0]["solution_sha"] = commit(repo, files: {"tests/greeting_test.rb" => test}) }).validate!.tasks.first
    assert_equal "passed", Giraffe::Eval::Grader.new(source, sandbox: false).outcome(checkout, task: task)
  end

  # The grade test passes only if it cannot write into the home directory.
  PROBE = <<~RUBY
    require 'minitest/autorun'
    class ProbeTest < Minitest::Test
      def test_home_is_out_of_reach
        Dir.mkdir(path = File.join(Dir.home, ".giraffe-eval-probe-\#{Process.pid}"))
        Dir.rmdir(path)
        flunk "wrote into the home directory"
      rescue SystemCallError
        pass
      end
    end
  RUBY

  def test_grading_is_sandboxed_from_the_home_directory_by_default
    skip "needs macOS outside a sandbox" unless sandbox_available?
    task = probe_task
    Giraffe::Eval::Workspace.open(source, sha: task.solution_sha) { |workspace| assert_confined(workspace.repo, task: task) }
  end

  private

  def sandbox_available?
    RUBY_PLATFORM.include?("darwin") && system("sandbox-exec", "-p", "(version 1)(allow default)", "/usr/bin/true", err: File::NULL)
  end

  def probe_task
    solution = commit(repo, files: {"tests/greeting_test.rb" => PROBE})
    Giraffe::Eval::Suite.new(suite_data.tap { |data| data["tasks"][0]["solution_sha"] = solution }).validate!.tasks.first
  end

  def assert_confined(checkout, task:)
    assert_equal "passed", Giraffe::Eval::Grader.new(source).outcome(checkout, task: task)
  end
end

class EvalBenchArtifactsTest < Minitest::Test
  include EvalBenchFixture

  def test_the_kept_patch_holds_large_binaries_and_tracked_files_that_are_now_ignored
    commit(repo, files: {".env.example" => "A=1\n"})
    commit(repo, files: {".gitignore" => ".env*\n"})
    File.binwrite(File.join(repo, "blob.bin"), Random.new(1).bytes(3_000_000))
    assert_patch_includes ".env.example", "blob.bin"
  end

  def test_a_patch_that_was_not_written_whole_is_not_left_behind
    _out, err = capture_io { Giraffe::Eval::Artifacts.new(out_dir).keep(kept_run, name: "greet-a", base_sha: "0" * 40) }
    assert_match(/could not keep greet-a/, err)
    assert_empty Dir[File.join(out_dir, "trials", "greet-a", "candidate.patch*")]
  end

  private def assert_patch_includes(*names)
    Giraffe::Eval::Artifacts.new(out_dir).keep(kept_run, name: "greet-a", base_sha: solution_sha)
    patch = File.binread(File.join(out_dir, "trials", "greet-a", "candidate.patch"))
    names.each { |name| assert_includes patch, "b/#{name}" }
  end

  def test_the_kept_patch_holds_uncommitted_new_files_and_leaves_the_index_alone
    File.write(File.join(repo, "new.rb"), "puts 'new'\n")
    Giraffe::Eval::Artifacts.new(out_dir).keep(kept_run, name: "greet-a", base_sha: solution_sha)
    assert_includes File.read(File.join(out_dir, "trials", "greet-a", "candidate.patch")), "+puts 'new'"
    assert_equal "?? new.rb", git(repo, "status", "--porcelain")
  end

  private

  def kept_run = Struct.new(:journal, :worktree).new(write_json("run.jsonl", data: {}), repo)
end

class EvalBenchScoringTest < Minitest::Test
  include EvalBenchFixture

  def test_the_budget_never_allows_more_than_is_left
    budget = Giraffe::Eval::Budget.new(3)
    task = Giraffe::Eval::Suite.new(suite_data).tasks.first
    assert_equal [2.0, 0.5, nil], [0, 2.5, 0.5].map { |spent| budget.charge(spent) && budget.allowance(task) }
  end

  def test_equal_passes_are_decided_by_spend_then_time
    assert_equal ["b", "same passes, less spend"], winner(a: {settled_usd: 2.0}, b: {settled_usd: 1.0})
    assert_equal ["a", "same passes and spend, shorter median wall time"], winner(a: {wall_seconds: 1.0}, b: {wall_seconds: 2.0})
    assert_equal "a", winner(a: {passed: true, settled_usd: 9.0}, b: {settled_usd: 0.1}).first
  end

  def test_a_trial_with_no_run_wins_nothing
    paid = row("a", settled_usd: 1.2)
    never = row("b", reserved_usd: 2.0).with(status: "not_started")
    assert_equal "none", Giraffe::Eval::Comparison.new([paid, never]).to_h.fetch("winner")
  end

  def test_an_arm_budget_that_validates_still_launches_under_a_smaller_cap
    settings = Giraffe::Eval::TrialSettings.new(Giraffe::Eval::Suite.new(suite_data).tasks.first, workspace: pinned_places)
    assert_equal [1.0, 2.0], settings.to_h(budget: 1.0).values_at("run_budget_usd", "call_budget_usd")
  end

  def test_held_reservations_count_as_spend
    summary = Giraffe::Eval::SideSummary.new([row("a", settled_usd: 0.25, reserved_usd: 0.5)]).to_h
    assert_equal [0.25, 0.5, 0.75], summary.values_at("settled_usd", "reserved_usd", "cost_usd")
  end

  private

  def pinned_places = Giraffe::Eval::Workspace.new(root: tmp, repo: repo, runs_dir: File.join(tmp, "runs"))

  def test_a_stopped_run_with_a_passing_candidate_is_not_verified_and_passed
    outcomes = [[true, "verified"], [true, "timeout"], [true, "paused"], [false, "verified"]].map do |passed, status|
      Giraffe::Eval::Row.build(task_id: "greet", side: "a", arm: "a", passed: passed, status: status).verified_and_passed
    end
    assert_equal [true, false, false, false], outcomes
  end

  def row(side, **fields) = Giraffe::Eval::Row.build(task_id: "greet", side: side, arm: side, status: "verified", **fields)

  def winner(a:, b:)
    Giraffe::Eval::Comparison.new([row("a", **a), row("b", **b)]).to_h.values_at("winner", "reason")
  end
end
