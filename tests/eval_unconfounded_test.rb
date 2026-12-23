# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "tmpdir"
require_relative "support/eval_bench_fixture"

# The style checks a Giraffe trial runs at VERIFY, against real RuboCop and Sandi.
class EvalStyleChecksTest < Minitest::Test
  include EvalBenchFixture

  CLEAN = "# frozen_string_literal: true\n\ndef one = 1\n"
  LONG = "def long\n#{"  puts 1\n" * 9}end\n"
  GUARDED = "class A\n  def initialize(b) = @b = b\n  def c = @b.to_s\nend\n"

  def test_only_a_repository_set_up_for_a_style_tool_gets_its_check
    configure_style
    assert_equal %w[rubocop sandi], style_commands.map { |argv| argv[-2] }
    assert(style_commands.all? { |argv| argv.first(3) == %w[env -u OPENROUTER_API_KEY] })
    FileUtils.rm(File.join(repo, "Gemfile"))
    assert_empty style_commands
  end

  def test_the_whitespace_check_sees_files_git_does_not_track_yet
    base = styled_base
    assert_equal 0, whitespace_status(base)
    write_file(File.join(repo, "notes.md"), body: "trailing \n")
    assert_equal 1, whitespace_status(base)
  end

  def test_a_whitespace_check_that_git_could_not_run_is_not_clean
    styled_base
    assert_equal 1, whitespace_status("0" * 40)
  end

  def test_each_tool_judges_only_the_changed_ruby_files
    base = styled_base
    assert_equal [0, 0], statuses(base)
    judged = [CLEAN, LONG, GUARDED].map { |body| write_file(File.join(repo, "lib/new.rb"), body: body) && statuses(base) }
    assert_equal [[0, 0], [1, 0], [0, 1]], judged
  end

  def test_committed_changes_count_and_deleted_files_do_not
    base = styled_base
    commit(repo, files: {"lib/new.rb" => GUARDED})
    assert_equal [0, 1], statuses(base)
    FileUtils.rm(File.join(repo, "lib/new.rb"))
    assert_equal [0, 0], statuses(base)
  end

  def test_the_gate_agrees_with_the_grader_and_leaves_the_judgments_alone
    base = styled_base
    write_file(File.join(repo, "lib/new.rb"), body: GUARDED + LONG)
    graded = Giraffe::Eval::ComplianceGrader.new(sandbox: false).evaluate(repo, task: task.with(base_sha: base), trace: {})
    assert_equal [[1, 1], [false, false]], [statuses(base), graded.values_at(:rubocop_clean, :sandi_clean)]
    assert_equal ["{}\n", "lib/new.rb"], [File.read(File.join(repo, ".sandi-judgments.json")), git(repo, "ls-files", "-mo")]
  end

  private

  def task = Giraffe::Eval::Suite.new(suite_data).tasks.first
  def workspace = Giraffe::Eval::Workspace.new(root: tmp, repo: repo, runs_dir: File.join(tmp, "runs"))

  def commands(pin) = Giraffe::Eval::TrialSettings.new(pin, workspace: workspace).to_h(budget: 1.0).fetch("checks")
  def style_commands(pin = task) = commands(pin).select { |argv| argv.include?("bundle") }
  def whitespace_status(base) = Dir.chdir(repo) { system(*commands(task.with(base_sha: base)).first, out: File::NULL) } ? 0 : Process.last_status.exitstatus

  def configure_style
    FileUtils.cp([".rubocop.yml", ".sandi.yml", "Gemfile"].map { |name| File.join(ROOT, name) }, repo)
    File.write(File.join(repo, ".sandi-judgments.json"), "{}\n")
    FileUtils.cp(Giraffe::Eval::Workspace::STYLE_SCRIPT, workspace.style_script)
  end

  # Code from before the ticket is not the candidate's to answer for.
  def styled_base
    configure_style
    commit(repo, files: {"lib/old.rb" => GUARDED + LONG})
  end

  def statuses(base)
    env = {"BUNDLE_GEMFILE" => File.join(ROOT, "Gemfile")}
    checks = Giraffe::Checks.new({"sandbox_checks" => false, "check_timeout" => 60, "check_env" => env})
    checks.run(repo, commands: style_commands(task.with(base_sha: base))).map { |row| row["exit_code"] }
  end
end

class EvalVerifyTraceTest < Minitest::Test
  EDIT = {kind: :edit, paths: ["lib/giraffe_build"]}.freeze
  STYLE = %w[env -u OPENROUTER_API_KEY bundle exec ruby /w/changed_style.rb].freeze
  TEST = {"command" => ["/opt/ruby/bin/ruby", "-Ilib", "-Itests", "tests/a_test.rb"], "exit_code" => 0, "test_summary" => [{"runs" => 1}]}.freeze
  DIFF = {"command" => %w[git diff --check abc], "exit_code" => 0}.freeze

  def test_verify_is_credited_for_each_check_it_ran
    assert_equal [true, true], credited(DIFF, TEST, style("rubocop"), style("sandi"))
    assert_equal [true, false], credited(DIFF, TEST)
  end

  def test_a_clean_diff_or_lint_run_does_not_stand_in_for_a_failing_test
    assert_equal [false, true], credited(DIFF, TEST.merge("exit_code" => 1), style("rubocop"))
  end

  def test_a_style_check_that_could_not_start_is_not_credited
    assert_equal [true, false], credited(TEST, style("rubocop", exit_code: 127))
  end

  private

  def style(tool, exit_code: 0) = {"command" => [*STYLE, tool, "abc1234"], "exit_code" => exit_code}

  def credited(*checks)
    events = [EDIT, *verify_events("checks" => checks, "failures" => 0)]
    Giraffe::Eval::TraceAnalyzer.from_vanilla(events).values_at(:ran_tests_after_final_edit, :ran_lint_or_style)
  end

  def verify_events(report)
    snapshot = {"artifacts" => [{"family" => "verification", "attempt_id" => "v1"}]}
    run = Struct.new(:events, :coordinator, :path).new([{"e" => "node", "phase" => "done", "node" => "VERIFY", "attempt_id" => "v1"}],
                                                       Struct.new(:snapshot).new(snapshot), "run.jsonl")
    Giraffe::Eval::GiraffeTrace.new(run, contract: contract(report)).events
  end

  def contract(report)
    Struct.new(:report) do
      def read_artifact!(_record, artifact_path:) = report
    end.new(report)
  end
end

class EvalPartialSpendTest < Minitest::Test
  USAGE = {"input_tokens" => 1000, "output_tokens" => 1000, "cache_creation_input_tokens" => 10_000, "cache_read_input_tokens" => 100_000,
           "cache_creation" => {"ephemeral_5m_input_tokens" => 0, "ephemeral_1h_input_tokens" => 10_000}}.freeze
  # At $2 in, $10 out, $0.10 read and double the input rate for an hour's cache.
  MESSAGE_USD = 0.062

  def test_a_session_killed_before_its_bill_settles_what_its_messages_used
    metrics = metrics_of(streamed("m1"), streamed("m1"), streamed("m2"))
    assert_equal ["incomplete", 2 * MESSAGE_USD], metrics.values_at(:status, :settled_usd)
    assert_in_delta 2.0, metrics[:settled_usd] + metrics[:reserved_usd]
  end

  def test_the_bill_replaces_the_estimate_when_it_arrives
    bill = {"type" => "result", "subtype" => "success", "is_error" => false, "num_turns" => 2, "total_cost_usd" => 0.5}
    assert_equal [0.5, 0.0], metrics_of(streamed("m1"), bill).values_at(:settled_usd, :reserved_usd)
  end

  def test_what_cannot_be_priced_stays_reserved
    [[], [streamed("m1", model: "<synthetic>")], [{"type" => "assistant", "message" => {"content" => []}}]].each do |rows|
      assert_equal [0.0, 2.0], metrics_of(*rows).values_at(:settled_usd, :reserved_usd)
    end
  end

  def test_a_session_past_its_allowance_reserves_nothing_more
    assert_equal 0.0, metrics_of(*(1..40).map { |n| streamed("m#{n}") })[:reserved_usd]
  end

  private

  def streamed(id, model: "claude-sonnet-5-6") = {"type" => "assistant", "message" => {"id" => id, "model" => model, "usage" => USAGE, "content" => []}}

  def metrics_of(*rows)
    spec = Giraffe::Eval::VanillaTranscript::Spec.new(runner: "claude", model: "claude-sonnet-5-6", allowance: 2.0, repo_dir: "/r")
    Giraffe::Eval::VanillaTranscript.new(rows.map { |row| JSON.generate(row) }, spec: spec).metrics
  end
end

class EvalVanillaTimeoutTest < Minitest::Test
  include EvalBenchFixture

  # A stand-in for the claude command that streams one message and never finishes.
  HANGS = <<~SH
    #!/bin/sh
    cat > "$(dirname "$0")/prompt.txt"
    printf '%s\\n' '{"type":"assistant","message":{"id":"m1","model":"claude-sonnet-5-6","content":[],"usage":{"input_tokens":100000,"output_tokens":1000}}}'
    exec sleep 60
  SH

  def test_a_timed_out_trial_keeps_what_it_is_known_to_have_spent
    metrics = run_hanging_trial.fetch(:metrics)
    assert_equal ["timeout", 0.21, 0.79], metrics.values_at(:status, :settled_usd, :reserved_usd)
    prompt = File.read(File.join(tmp, "bin", "prompt.txt"))
    assert_includes prompt, "targeted test files for changed code plus RuboCop and Sandi on changed files"
    assert_includes prompt, "    git diff --check abc\n"
  end

  private

  def run_hanging_trial
    claude = File.join(tmp, "bin", "claude").tap { |path| write_file(path, body: HANGS) && File.chmod(0o755, path) }
    settings = Giraffe::Eval::Presets::VANILLA.fetch("vanilla-sonnet56-medium")
                                              .merge("claude_bin" => claude, "run_budget_usd" => 1.0, "max_run_seconds" => 2, "checks" => [%w[git diff --check abc]])
    Giraffe::Eval::VanillaRunner.new(out_dir: out_dir, grace: 0).call(Giraffe::Eval::Suite.new(suite_data).tasks.first, settings: settings, workspace: workspace, name: "hangs")
  end

  def workspace = Giraffe::Eval::Workspace.new(root: tmp, repo: repo, runs_dir: File.join(tmp, "runs"))
end

class EvalLeanPresetTest < Minitest::Test
  include EvalBenchFixture

  def test_inline_presets_pin_the_model_and_drop_investigate
    {"inline-sonnet56-medium" => "claude-sonnet-5-6[medium]", "inline-sonnet56-high" => "claude-sonnet-5-6[high]"}.each do |name, model|
      settings = Giraffe::Eval::Arm.resolve(name).tap { |arm| arm.validate!(places) }.settings(places)
      assert_equal [model, {"removed" => ["INVESTIGATE"], "finish" => "VERIFY"}], settings.values_at("model", "workflow")
    end
  end
end
