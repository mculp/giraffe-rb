# frozen_string_literal: true

require "fileutils"
require "json"
require "minitest/autorun"
require "open3"
require "stringio"
require "tmpdir"
require_relative "../evals/ab_bench/cli"

# Offline schema, privacy, and red-on-base/green-on-solution dry-run tests for the pinned-commit bench.
class AbBenchDryRunTest < Minitest::Test
  REPO_ROOT = File.expand_path("..", __dir__)
  TASKS_PATH = File.join(REPO_ROOT, "evals", "ab_bench", "tasks.json")

  def test_tasks_catalog_has_five_public_pinned_commits
    tasks = JSON.parse(File.read(TASKS_PATH))
    assert_equal 5, tasks.size
    tasks.each { |task| assert_valid_task(task) }
  end

  def test_cli_dry_run_verifies_fail_on_base_and_pass_on_solution
    Dir.mktmpdir("ab-bench-dry-") { |tmp| assert_two_commit_dry_run(tmp) }
  end

  def test_worktree_cleanup_handles_missing_sha_without_nil_type_error
    Dir.mktmpdir("ab-bench-missing-") do |tmp|
      repo = init_temp_repo(File.join(tmp, "repo"))
      err = assert_raises(RuntimeError) { GiraffeAbBench::Worktree.new(repo_root: repo).with_checkout(sha: "0" * 40) { |_| nil } }
      assert_match(/git worktree add .* failed/, err.message)
    end
  end

  private

  def assert_two_commit_dry_run(tmp)
    repo, tasks_file = build_two_commit_fixture(tmp)
    out = StringIO.new
    code = GiraffeAbBench::Cli.run(["--dry-run", "--tasks-file", tasks_file, "--tasks", "sample_fix"], repo_root: repo, io: out)
    assert_equal [0, false, true, true], [code, *JSON.parse(out.string).first.values_at("base_passed", "solution_passed", "verified")]
  end

  def build_two_commit_fixture(tmp)
    repo = init_temp_repo(File.join(tmp, "repo"))
    base_sha = commit_file(repo, rel: "lib/demo.rb", content: "module Demo; def self.value = 'broken'; end\n", msg: "base")
    sol_sha = commit_solution(repo)
    [repo, write_tasks_file(tmp, base_sha: base_sha, sol_sha: sol_sha)]
  end

  def init_temp_repo(repo)
    FileUtils.mkdir_p(repo)
    git_in(repo, "init", "-q", "-b", "main")
    [["user.name", "Bench Test"], ["user.email", "bench@example.test"], ["commit.gpgsign", "false"]].each { |k, v| git_in(repo, "config", k, v) }
    repo
  end

  def commit_solution(repo)
    write_in(repo, rel: "lib/demo.rb", content: "module Demo; def self.value = 'fixed'; end\n")
    test_body = "require 'minitest/autorun'\nrequire 'demo'\nclass DemoTest < Minitest::Test\n  def test_value = assert_equal('fixed', Demo.value)\nend\n"
    commit_file(repo, rel: "tests/demo_test.rb", content: test_body, msg: "fix")
  end

  def commit_file(repo, rel:, content:, msg:)
    write_in(repo, rel: rel, content: content)
    git_in(repo, "add", ".")
    git_in(repo, "commit", "-q", "-m", msg)
    git_in(repo, "rev-parse", "HEAD")
  end

  def write_in(repo, rel:, content:)
    full = File.join(repo, rel)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, content)
  end

  def write_tasks_file(tmp, base_sha:, sol_sha:)
    path = File.join(tmp, "tasks.json")
    row = {"id" => "sample_fix", "title" => "Fix Demo", "subsystem" => "demo", "repo" => "mculp/giraffe-rb",
           "base_sha" => base_sha, "solution_sha" => sol_sha, "grade_tests" => ["tests/demo_test.rb"], "prompt" => "Fix it."}
    File.write(path, JSON.generate([row]))
    path
  end

  def git_in(repo, *args)
    out, err, status = Open3.capture3({"GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1"}, "git", "-C", repo, *args)
    raise "git failed: #{err}" unless status.success?
    out.strip
  end

  def assert_valid_task(task)
    assert_equal "mculp/giraffe-rb", task["repo"]
    assert_match(/\A[0-9a-f]{40}\z/, task["base_sha"])
    assert_match(/\A[0-9a-f]{40}\z/, task["solution_sha"])
    refute_empty task["grade_tests"]
    refute_match(/AIE-\d+/i, JSON.generate(task))
  end
end

# Offline parsing tests for ClaudeClient, OpencodeClient, ReviewVerdict, and Grader.
class AbBenchClientsTest < Minitest::Test
  FakeExec = Data.define(:result) do
    def capture(_argv, cwd:, env: {}, options: {}) = result
  end

  def test_claude_client_parses_verbose_event_array_and_tokens
    metric = run_claude(stdout: JSON.generate(claude_verbose_payload))
    actual = [metric.model_calls, metric.input_tokens, metric.output_tokens, metric.estimated_cost_usd, metric.model_ids, metric.error]
    assert_equal [1, 100, 25, 0.04, ["claude-sonnet-5-5"], nil], actual
  end

  def test_opencode_client_parses_json_events_and_zero_cost
    metric = run_opencode(stdout: opencode_ndjson_payload)
    assert_equal ["Brief line", 70, 12, 0.0, nil], [metric.text, metric.input_tokens, metric.output_tokens, metric.estimated_cost_usd, metric.error]
  end

  def test_review_verdict_parses_approve_and_revise_json
    assert_equal [false, []], GiraffeAbBench::ReviewVerdict.parse('{"verdict":"approve","defects":[]}')
    assert_equal [true, ["missing nil guard"]],
                 GiraffeAbBench::ReviewVerdict.parse('Verdict: {"verdict":"revise","defects":["missing nil guard"]}')
    assert_equal [false, []], GiraffeAbBench::ReviewVerdict.parse("not json")
  end

  private

  def claude_verbose_payload
    [{"type" => "system"}, {"type" => "result", "is_error" => false, "result" => "done", "total_cost_usd" => 0.04,
                            "usage" => {"input_tokens" => 10, "cache_read_input_tokens" => 90, "output_tokens" => 25},
                            "modelUsage" => {"claude-sonnet-5-5" => {}}}]
  end

  def opencode_ndjson_payload
    [JSON.generate({"type" => "text", "part" => {"text" => "Brief line"}}),
     JSON.generate({"type" => "step_finish", "part" => {"cost" => 0, "tokens" => {"input" => 50, "output" => 12, "cache" => {"read" => 20, "write" => 0}}}})].join("\n")
  end

  def run_claude(stdout:)
    res = GiraffeAbBench::CommandExec::Result.new(stdout: stdout, stderr: "", status: 0, timed_out: false, wall_seconds: 0.5)
    GiraffeAbBench::ClaudeClient.new(exec: FakeExec.new(result: res)).run(prompt: "hi", cwd: ".")
  end

  def run_opencode(stdout:)
    res = GiraffeAbBench::CommandExec::Result.new(stdout: stdout, stderr: "", status: 0, timed_out: false, wall_seconds: 0.5)
    GiraffeAbBench::OpencodeClient.new(exec: FakeExec.new(result: res)).run(prompt: "hi", cwd: ".")
  end
end

# Offline topology tests for A/B arms, Scorecard aggregation, and MarkdownReport rendering.
class AbBenchArmsAndScorecardTest < Minitest::Test
  FakeClient = Data.define(:replies) do
    def run(**) = replies.shift
  end
  FakeWorktree = Data.define(:diff) do
    def diff_text(worktree:) = diff
  end

  def test_adversarial_review_triggers_targeted_fix_when_defects_found
    build = FakeClient.new(replies: [metric("built", cost: 0.1), metric("fixed", cost: 0.05)])
    review = FakeClient.new(replies: [metric('{"verdict":"revise","defects":["edge case"]}', cost: 0.04)])
    arm = GiraffeAbBench::AdversarialReviewArm.new(build_client: build, review_client: review, worktree_manager: FakeWorktree.new(diff: "+fix"))
    summary = arm.execute(task: sample_task, worktree: ".").summary
    assert_equal [3, 0.19], [summary["model_calls"], summary["estimated_cost_usd"]]
  end

  def test_cheap_research_hands_brief_to_build
    research = FakeClient.new(replies: [metric("Check lib/foo.rb:12", cost: 0.0, model: "opencode/deepseek-v4.1-flash-free")])
    build = FakeClient.new(replies: [metric("done", cost: 0.08)])
    arm = GiraffeAbBench::CheapResearchArm.new(research_client: research, build_client: build)
    summary = arm.execute(task: sample_task, worktree: ".").summary
    assert_equal [2, ["opencode/deepseek-v4.1-flash-free", "claude-sonnet-5-5"]], [summary["model_calls"], summary["model_ids"]]
  end

  def test_scorecard_and_markdown_report_summarize_both_axes
    rows = %w[self_introspection adversarial_review inline_research cheap_research].map { |arm| trial(arm: arm, passed: arm != "cheap_research", wall: 12.0) }
    summary = GiraffeAbBench::Scorecard.new(tasks: [sample_task], rows: rows).summary
    md = GiraffeAbBench::MarkdownReport.new(summary: summary, tasks: [sample_task]).render
    assert_includes md, "Axis A — Review Topology"
    assert_includes md, "Axis B — Research Model Tier"
  end

  private

  def metric(text, cost:, model: "claude-sonnet-5-5")
    GiraffeAbBench::CallMetric.new(text: text, model_calls: 1, input_tokens: 100, output_tokens: 20,
                                   estimated_cost_usd: cost, model_ids: [model], error: nil)
  end

  def sample_task
    {"id" => "t1", "title" => "Fix bug", "subsystem" => "core", "base_sha" => "a" * 40,
     "solution_sha" => "b" * 40, "grade_tests" => ["tests/t_test.rb"], "prompt" => "Fix it."}
  end

  def trial(arm:, passed:, wall:)
    {"task_id" => "t1", "arm" => arm, "passed" => passed, "tests_run" => 4, "failures" => passed ? 0 : 1,
     "wall_seconds" => wall, "model_calls" => 1, "input_tokens" => 100, "output_tokens" => 20,
     "estimated_cost_usd" => 0.05, "model_ids" => ["claude-sonnet-5-5"], "diff_lines" => 5, "error" => nil}
  end
end
