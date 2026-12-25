# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "tmpdir"
require_relative "support/eval_bench_fixture"
require_relative "../lib/giraffe/eval/compliance_grader"
require_relative "../lib/giraffe/eval/markdown"
require_relative "../lib/giraffe/eval/scope_inspector"
require_relative "../lib/giraffe/eval/trace_analyzer"
require_relative "../lib/giraffe/eval/vanilla_argv"
require_relative "../lib/giraffe/eval/vanilla_stream"
require_relative "../lib/giraffe/eval/vanilla_transcript"

class EvalVanillaPresetsAndArgvTest < Minitest::Test
  include EvalBenchFixture

  def test_builtin_vanilla_presets_resolve_and_validate
    %w[vanilla-sonnet56-medium vanilla-sonnet56-high vanilla-opus56-max vanilla-codex-astra].each do |name|
      check_vanilla_preset(name)
    end
  end

  def test_trial_defaults_collaborators_when_options_contain_nils
    trial = Giraffe::Eval::Trial.new(source, grader: Giraffe::Eval::Grader.new(source, sandbox: false),
                                     out_dir: out_dir, options: {vanilla_runner: nil, compliance: nil})
    assert_kind_of Giraffe::Eval::VanillaRunner, trial.vanilla_runner
    assert_kind_of Giraffe::Eval::ComplianceGrader, trial.compliance
  end

  def test_custom_vanilla_arm_file_validates
    custom = arm_file("my-vanilla", overrides: {"mode" => "vanilla", "runner" => "claude", "model" => "claude-sonnet-5-6", "effort" => "high"})
    arm = Giraffe::Eval::Arm.resolve(custom)
    assert arm.vanilla?
    arm.validate!(places)
  end

  def test_custom_vanilla_arm_file_rejects_fixed_keys
    bad = arm_file("bad-vanilla", overrides: {"mode" => "vanilla", "runner" => "claude", "model" => "claude-sonnet-5-6", "run_budget_usd" => 99})
    assert_raises(Giraffe::Error) { Giraffe::Eval::Arm.resolve(bad) }
  end

  def test_claude_argv_and_env_scrubbing
    argv = claude_argv
    assert_includes argv.to_a, "--settings"
    assert_equal "default", argv.to_a[argv.to_a.index("--permission-mode") + 1]
    assert_equal "1", argv.env["CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"]
    refute argv.env.key?("OPENROUTER_API_KEY")
  end

  def test_codex_arm_requires_explicit_opt_in_under_budget_cap
    codex = Giraffe::Eval::Arm.resolve("vanilla-codex-astra")
    assert_raises(Giraffe::Error) { codex.validate!(places, enforce_budget: true) }
    opted = Giraffe::Eval::Arm.new(name: "c", overrides: codex.overrides.merge("allow_uncapped_budget" => true))
    opted.validate!(places, enforce_budget: true)
  end

  def test_codex_argv_includes_json_and_effort
    argv = Giraffe::Eval::VanillaArgv.new({"runner" => "codex", "model" => "gpt-6.3-astra", "effort" => "high"},
                                          prompt: "fix", budget_usd: 2.0, cwd: "/tmp/repo")
    assert_includes argv.to_a, "--json"
    assert_includes argv.to_a, "model_reasoning_effort=high"
  end

  def test_vanilla_stream_captures_output_and_reaps_timed_out_child
    transcript = File.join(tmp, "vanilla.jsonl")
    res = Giraffe::Eval::VanillaStream.new.call(slow_request(transcript))
    assert res["timed_out"]
    assert_equal 124, res["status"]
    assert_includes File.read(transcript), '{"type":"assistant"}'
  end

  # As when a person stops a bench. A session that went on would go on spending.
  def test_a_stopped_thread_ends_its_session
    transcript = File.join(tmp, "vanilla.jsonl")
    session = Thread.new { Giraffe::Eval::VanillaStream.new.call(slow_request(transcript, timeout: 60)) }.tap { |thread| thread.report_on_exception = false }
    sleep(0.05) until File.size?(transcript)
    Giraffe::Command.stop(session)
    assert_raises(Giraffe::Cancelled) { session.join(3) || flunk("the session is still running") }
  end

  private

  def check_vanilla_preset(name)
    arm = Giraffe::Eval::Arm.resolve(name)
    assert arm.vanilla?, name
    assert_equal "vanilla", arm.mode
    arm.validate!(places)
  end

  def claude_argv
    Giraffe::Eval::VanillaArgv.new({"runner" => "claude", "model" => "claude-sonnet-5-6", "effort" => "medium"},
                                   prompt: "fix", budget_usd: 1.5, cwd: "/tmp/repo")
  end

  def slow_request(transcript, timeout: 0.3)
    Giraffe::Eval::VanillaStream::Request.new(argv: [RbConfig.ruby, "-e", "STDOUT.sync=true; puts '{\"type\":\"assistant\"}'; sleep 5"],
                                              cwd: tmp, env: ENV.slice("PATH"), input: "", transcript_path: transcript, timeout: timeout)
  end
end

class EvalVanillaTranscriptAndTraceTest < Minitest::Test
  def test_claude_stream_parses_cost_turns_and_trace
    parsed = parse_claude(compliant_claude_lines)
    assert_equal ["completed", 0.42, 0.0, 4], parsed.metrics.values_at(:status, :settled_usd, :reserved_usd, :model_calls)
    expected = {reproduced_before_fix: true, ran_tests_after_final_edit: true, ran_lint_or_style: true}
    assert_equal expected, Giraffe::Eval::TraceAnalyzer.from_vanilla(parsed.trace)
  end

  def test_claude_stream_flags_skipped_repro_and_post_edit_test
    parsed = parse_claude(shortcut_claude_lines)
    expected = {reproduced_before_fix: false, ran_tests_after_final_edit: false, ran_lint_or_style: false}
    assert_equal expected, Giraffe::Eval::TraceAnalyzer.from_vanilla(parsed.trace)
  end

  def test_codex_stream_parses_commands_edits_and_unknown_cost
    parsed = parse_codex(codex_lines)
    assert_equal ["completed", 0.0, 2.0, 1], parsed.metrics.values_at(:status, :settled_usd, :reserved_usd, :model_calls)
    expected = {reproduced_before_fix: true, ran_tests_after_final_edit: true, ran_lint_or_style: false}
    assert_equal expected, Giraffe::Eval::TraceAnalyzer.from_vanilla(parsed.trace)
  end

  def test_compound_shell_edit_and_test_preserves_order
    rows = [tool_use("c1", name: "Bash", input: {"command" => "git apply /tmp/fix.patch && bin/test"}),
            tool_result("c1", error: false, content: "12 runs, 20 assertions, 0 failures")]
    trace = Giraffe::Eval::TraceAnalyzer.from_vanilla(parse_claude(rows).trace)
    assert_equal true, trace[:ran_tests_after_final_edit]
  end

  def test_semicolon_separated_chain_does_not_credit_earlier_test
    cmd = "git apply /tmp/fix.patch && git diff --check && ruby -Ilib -Itests tests/branch_prefix_test.rb; git status && git diff --stat"
    rows = [tool_use("c1", name: "Bash", input: {"command" => cmd}), tool_result("c1", error: false, content: "ok")]
    assert_equal false, Giraffe::Eval::TraceAnalyzer.from_vanilla(parse_claude(rows).trace)[:ran_tests_after_final_edit]
  end

  def test_failing_targeted_ruby_probe_credits_reproduction_before_edit
    rows = [tool_use("p1", name: "Bash", input: {"command" => "ruby -Ilib -rgiraffe/branch_name -e 'abort \"bad\"'"}),
            tool_result("p1", error: true, content: "bad"),
            tool_use("e1", name: "Edit", input: {"file_path" => "/work/repo/lib/branch_name.rb"})]
    assert_equal true, Giraffe::Eval::TraceAnalyzer.from_vanilla(parse_claude(rows).trace)[:reproduced_before_fix]
  end

  def test_or_fallback_masks_failed_test_in_final_chain
    cmd = "git status; ruby -Ilib -Itests tests/branch_prefix_test.rb || true && git diff --check"
    rows = [tool_use("e1", name: "Edit", input: {"file_path" => "/work/repo/lib/x.rb"}),
            tool_use("c1", name: "Bash", input: {"command" => cmd}), tool_result("c1", error: false, content: "")]
    assert_equal false, Giraffe::Eval::TraceAnalyzer.from_vanilla(parse_claude(rows).trace)[:ran_tests_after_final_edit]
  end

  def test_newline_after_and_preserves_chain_for_passing_test
    cmd = "ruby -Ilib -Itests tests/branch_prefix_test.rb >/tmp/eval-tests.log &&\ngit diff --check"
    rows = [tool_use("e1", name: "Edit", input: {"file_path" => "/work/repo/lib/x.rb"}),
            tool_use("c1", name: "Bash", input: {"command" => cmd}), tool_result("c1", error: false, content: "")]
    assert_equal true, Giraffe::Eval::TraceAnalyzer.from_vanilla(parse_claude(rows).trace)[:ran_tests_after_final_edit]
  end

  def test_bare_ruby_inspection_does_not_credit_test_run
    rows = [tool_use("e1", name: "Edit", input: {"file_path" => "/work/repo/lib/foo.rb"}),
            tool_use("c1", name: "Bash", input: {"command" => "ruby -e \"puts File.read('lib/foo.rb')\""}),
            tool_result("c1", error: false, content: "puts :hi")]
    assert_equal false, Giraffe::Eval::TraceAnalyzer.from_vanilla(parse_claude(rows).trace)[:ran_tests_after_final_edit]
  end

  private

  def parse_claude(rows)
    spec = Giraffe::Eval::VanillaTranscript::Spec.new(runner: "claude", model: "claude-sonnet-5-6", allowance: 2.0, repo_dir: "/work/repo")
    Giraffe::Eval::VanillaTranscript.new(rows.map { |row| JSON.generate(row) }, spec: spec)
  end

  def parse_codex(rows)
    spec = Giraffe::Eval::VanillaTranscript::Spec.new(runner: "codex", model: "gpt-6.3-astra", allowance: 2.0, repo_dir: "/r")
    Giraffe::Eval::VanillaTranscript.new(rows.map { |row| JSON.generate(row) }, spec: spec)
  end

  def tool_use(id, name:, input:)
    {"type" => "assistant", "message" => {"content" => [{"type" => "tool_use", "id" => id, "name" => name, "input" => input}]}}
  end

  def tool_result(id, error:, content:)
    {"type" => "user", "message" => {"content" => [{"type" => "tool_result", "tool_use_id" => id, "is_error" => error, "content" => content}]}}
  end

  def compliant_claude_lines
    [*repro_and_edit_lines, *verify_and_lint_lines,
     {"type" => "result", "subtype" => "success", "is_error" => false, "num_turns" => 4, "total_cost_usd" => 0.42}]
  end

  def repro_and_edit_lines
    [tool_use("t1", name: "Bash", input: {"command" => "ruby -Ilib -Itests tests/foo_test.rb"}),
     tool_result("t1", error: true, content: "1 failures"),
     tool_use("t2", name: "Edit", input: {"file_path" => "/work/repo/lib/foo.rb"})]
  end

  def verify_and_lint_lines
    [tool_use("t3", name: "Bash", input: {"command" => "ruby -Ilib -Itests tests/foo_test.rb"}),
     tool_result("t3", error: false, content: "1 runs, 0 failures"),
     tool_use("t4", name: "Bash", input: {"command" => "bundle exec rubocop lib/foo.rb"}),
     tool_result("t4", error: false, content: "0 offenses")]
  end

  def shortcut_claude_lines
    [tool_use("e1", name: "Write", input: {"file_path" => "/work/repo/lib/foo.rb"}),
     {"type" => "result", "subtype" => "success", "is_error" => false, "num_turns" => 1, "total_cost_usd" => 0.1}]
  end

  def codex_lines
    [{"type" => "item.completed", "item" => {"type" => "command_execution", "command" => "ruby -Ilib -Itests tests/x_test.rb", "exit_code" => 1}},
     {"type" => "item.completed", "item" => {"type" => "file_change", "changes" => [{"path" => "/r/lib/x.rb", "kind" => "update"}]}},
     {"type" => "item.completed", "item" => {"type" => "command_execution", "command" => "ruby -Ilib -Itests tests/x_test.rb", "exit_code" => 0}},
     {"type" => "turn.completed", "usage" => {"input_tokens" => 100, "output_tokens" => 20}}]
  end
end

class EvalProbeMatchingTest < Minitest::Test
  def test_failed_search_or_inspection_gets_no_reproduction_credit
    rows = [use_bash("s1", cmd: "rg 'bin/giraffe' tests/branch_prefix_test.rb"), res("s1", err: true),
            use_bash("s2", cmd: "ruby -e \"puts File.read('missing.rb')\""), res("s2", err: true), edit("e1", path: "/work/repo/lib/branch_name.rb")]
    assert_equal false, summary_of(rows)[:reproduced_before_fix]
  end

  def test_relative_minitest_and_bash_bin_test_count_without_output
    ["ruby ./tests/branch_prefix_test.rb >/tmp/t.log", "ruby scripts/run_minitest.rb tests/a_test.rb:10", "bash bin/test"].each do |cmd|
      rows = [edit("e1", path: "/work/repo/lib/x.rb"), use_bash("c1", cmd: cmd), res("c1", err: false)]
      assert_equal true, summary_of(rows)[:ran_tests_after_final_edit], cmd
    end
  end

  def test_ruby_launched_bin_giraffe_probe_credits_reproduction
    rows = [use_bash("p1", cmd: "ruby bin/giraffe resume --max-run-seconds 300 /tmp/run.jsonl"), res("p1", err: true),
            edit("e1", path: "/work/repo/lib/cli_options.rb")]
    assert_equal true, summary_of(rows)[:reproduced_before_fix]
  end

  def test_ruby_syntax_check_gets_no_test_or_reproduction_credit
    repro = [use_bash("s1", cmd: "ruby -c bin/giraffe"), res("s1", err: true), edit("e1", path: "/work/repo/lib/x.rb")]
    verify = [edit("e1", path: "/work/repo/lib/x.rb"), use_bash("c1", cmd: "ruby -c scripts/run_minitest.rb"), res("c1", err: false),
              use_bash("c2", cmd: "ruby -c ./tests/run_minitest_test.rb"), res("c2", err: false)]
    assert_equal [false, false], [summary_of(repro)[:reproduced_before_fix], summary_of(verify)[:ran_tests_after_final_edit]]
  end

  def test_ruby_warning_and_verbose_flags_share_consistent_matching
    bad = [use_bash("s1", cmd: "ruby -W0 -e 'puts File.read(\"missing.rb\")'"), res("s1", err: true), edit("e1", path: "/work/repo/lib/x.rb")]
    app = [use_bash("a1", cmd: "ruby -W0 -Ilib -e 'require \"giraffe/cli_options\"; Giraffe::CliOptions.new(%w[resume --max-run-seconds 300]).parse'"), res("a1", err: true), edit("e1", path: "/work/repo/lib/x.rb")]
    good = [use_bash("p1", cmd: "ruby -W0 -e 'abort \"bad\"'"), res("p1", err: true), edit("e1", path: "/work/repo/lib/x.rb")]
    verbose = [edit("e1", path: "/work/repo/lib/x.rb"), use_bash("t1", cmd: "ruby -v ./tests/branch_prefix_test.rb >/tmp/t.log"), res("t1", err: false)]
    assert_equal [false, true, true, true], [summary_of(bad)[:reproduced_before_fix], summary_of(app)[:reproduced_before_fix], summary_of(good)[:reproduced_before_fix], summary_of(verbose)[:ran_tests_after_final_edit]]
  end

  private

  def use_bash(id, cmd:) = {"type" => "assistant", "message" => {"content" => [{"type" => "tool_use", "id" => id, "name" => "Bash", "input" => {"command" => cmd}}]}}
  def edit(id, path:) = {"type" => "assistant", "message" => {"content" => [{"type" => "tool_use", "id" => id, "name" => "Edit", "input" => {"file_path" => path}}]}}
  def res(id, err:) = {"type" => "user", "message" => {"content" => [{"type" => "tool_result", "tool_use_id" => id, "is_error" => err, "content" => ""}]}}

  def summary_of(rows)
    spec = Giraffe::Eval::VanillaTranscript::Spec.new(runner: "claude", model: "claude-sonnet-5-6", allowance: 2.0, repo_dir: "/work/repo")
    Giraffe::Eval::TraceAnalyzer.from_vanilla(Giraffe::Eval::VanillaTranscript.new(rows.map { |r| JSON.generate(r) }, spec: spec).trace)
  end
end

class EvalGiraffeTraceTest < Minitest::Test
  def test_giraffe_trace_credits_reproduced_and_rejects_failed_verify
    events = giraffe_trace_for(repro_status: "reproduced", evidence: [{"command" => "probe"}], verify_pass: false)
    summary = Giraffe::Eval::TraceAnalyzer.from_vanilla(events)
    assert_equal [true, false], [summary[:reproduced_before_fix], summary[:ran_tests_after_final_edit]]
  end

  def test_giraffe_trace_does_not_credit_not_applicable_repro
    events = giraffe_trace_for(repro_status: "not_applicable", evidence: [], verify_pass: true)
    summary = Giraffe::Eval::TraceAnalyzer.from_vanilla(events)
    assert_equal [false, true], [summary[:reproduced_before_fix], summary[:ran_tests_after_final_edit]]
  end

  private

  def giraffe_trace_for(repro_status:, evidence:, verify_pass:)
    run = fake_giraffe_run(repro_status: repro_status, evidence: evidence, verify_pass: verify_pass)
    contract = fake_contract(repro_status: repro_status, evidence: evidence)
    Giraffe::Eval::GiraffeTrace.new(run, contract: contract).events
  end

  def fake_giraffe_run(repro_status:, evidence:, verify_pass:)
    snap = {"outcomes" => {"v1" => [{"kind" => "verification", "pass" => verify_pass}]},
            "artifacts" => [{"family" => "repro_report", "attempt_id" => "r1"}]}
    Struct.new(:events, :coordinator, :config, :path).new(giraffe_done_events, Struct.new(:snapshot).new(snap), {}, "run.jsonl")
  end

  def giraffe_done_events
    [{"e" => "node", "phase" => "done", "node" => "REPRODUCE", "attempt_id" => "r1"},
     {"e" => "node", "phase" => "done", "node" => "BUILD", "attempt_id" => "b1"},
     {"e" => "node", "phase" => "done", "node" => "VERIFY", "attempt_id" => "v1"}]
  end

  def fake_contract(repro_status:, evidence:)
    payload = {"status" => repro_status, "evidence" => evidence}
    Struct.new(:payload) do
      def read_artifact!(_record, artifact_path:) = payload
    end.new(payload)
  end
end

class EvalBaseTestsCleanTest < Minitest::Test
  include EvalBenchFixture

  # base_sha asserts what the ticket changes, so holding a correct candidate to it would fail every correct candidate.
  def test_base_tests_clean_runs_the_candidates_version_of_a_test_the_solution_rewrote
    task = x_task(solution: 2)
    candidate_x(returns: 2, expects: 2)
    assert base_tests_clean?(task)
  end

  def test_base_tests_clean_fails_a_candidate_that_leaves_an_obsolete_test_red
    task = x_task(solution: 2)
    candidate_x(returns: 2, expects: 1)
    refute base_tests_clean?(task)
  end

  def test_base_tests_clean_restores_a_test_the_solution_left_alone
    task = x_task(solution: 1)
    candidate_x(returns: 3, expects: 3)
    refute base_tests_clean?(task)
  end

  def test_base_tests_clean_fails_a_candidate_that_deletes_the_test
    task = x_task(solution: 2)
    FileUtils.rm(File.join(repo, "tests/x_test.rb"))
    refute base_tests_clean?(task)
  end

  # Passing its own tests is not solving the ticket: only the solution's tests decide that.
  def test_the_held_out_grade_stays_apart_from_the_candidates_own_tests
    task = x_task(solution: 2)
    candidate_x(returns: 5, expects: 5)
    assert base_tests_clean?(task)
    assert_equal "failed", Giraffe::Eval::Grader.new(source, sandbox: false).outcome(repo, task: task)
  end

  def test_base_test_overlay_never_follows_symlink_outside_copy
    victim = File.join(tmp, "victim.rb").tap { |path| File.write(path, "KEEP") }
    task = symlink_base_test_task(victim)
    Giraffe::Eval::ComplianceGrader.new(sandbox: false).evaluate(repo, task: task, trace: {}, source: source)
    assert_equal "KEEP", File.read(victim)
  end

  private def base_tests_clean?(task)
    Giraffe::Eval::ComplianceGrader.new(sandbox: false).evaluate(repo, task: task, trace: {}, source: source)[:base_tests_clean]
  end

  # The solution's test expects what +solution+ says; when that is 1, it is base_sha's own test.
  private def x_task(solution:)
    base = commit(repo, files: {"lib/x.rb" => "def x = 1\n", "tests/x_test.rb" => x_test("assert_equal 1, x")})
    solved = commit(repo, files: {"lib/x.rb" => "def x = 1 + 0\nY = #{solution}\n", "tests/x_test.rb" => x_test("assert_equal #{solution}, x")})
    Giraffe::Eval::Task.new(id: "x", title: "X", prompt: "Return it.", base_sha: base, solution_sha: solved,
                            grade_tests: ["tests/x_test.rb"], max_cost_usd: 1.0, timeout_sec: 60)
  end

  private def symlink_base_test_task(victim)
    x_task(solution: 1).tap { link_victim_test(victim) }
  end

  private def link_victim_test(victim)
    FileUtils.rm_f(File.join(repo, "tests/x_test.rb"))
    File.symlink(victim, File.join(repo, "tests/x_test.rb"))
  end

  private def candidate_x(returns:, expects:)
    File.write(File.join(repo, "lib/x.rb"), "def x = #{returns}\n")
    File.write(File.join(repo, "tests/x_test.rb"), x_test("assert_equal #{expects}, x"))
  end

  private def x_test(assertion)
    "require 'minitest/autorun'\nrequire_relative '../lib/x'\nclass XT < Minitest::Test\n  def test_x = #{assertion}\nend\n"
  end
end

class EvalComplianceAndScorecardTest < Minitest::Test
  include EvalBenchFixture

  def test_scope_inspector_flags_probe_scripts_and_judgments_edits
    info = dirty_scope_info
    refute info[:scope_clean]
    assert_includes info[:unexpected_files], "probe.rb"
    assert_includes info[:unexpected_files], ".sandi-judgments.json"
  end

  def test_scope_inspector_allows_markdown_documentation
    info = scope_after(%w[docs/orca.md docs/guides/a.md docs/café.md docs/thé.md prompts/triage.md references/seed.md lib/greeter.rb])
    assert_equal [true, []], info.values_at(:scope_clean, :unexpected_files)
  end

  def test_scope_inspector_still_rejects_clutter_beside_the_documentation
    clutter = %w[NOTES.md docs/probe.rb docs/scratch-notes.md docs/out.log docs/dump.json docs/.env.md site/docs/a.md Gemfile.lock .github/a.md]
    assert_equal clutter.sort, scope_after(clutter)[:unexpected_files]
  end

  # Only git's index holds the name, since some file systems refuse it.
  def test_scope_inspector_flags_a_name_that_is_not_utf8
    commit(repo, files: {"app.rb" => "puts 'start'\n"})
    git(repo, "update-index", "--add", "--cacheinfo", "100644,#{git(repo, 'rev-parse', 'HEAD:app.rb')},lib/caf\xE9.rb")
    git(repo, "commit", "-qm", "Add a name in Latin-1")
    info = Giraffe::Eval::ScopeInspector.new(repo, base_sha: git(repo, "rev-parse", "HEAD")).inspect_changes
    assert_equal [false, ["lib/caf\uFFFD.rb"]], info.values_at(:scope_clean, :unexpected_files)
  end

  def test_scope_inspector_sees_both_ends_of_a_move_into_the_documentation
    base = commit(repo, files: {"README.md" => "A page long enough to be seen as a rename\n"})
    FileUtils.mkdir_p(File.join(repo, "docs"))
    git(repo, "mv", "README.md", "docs/overview.md")
    info = Giraffe::Eval::ScopeInspector.new(repo, base_sha: base).inspect_changes
    assert_equal [%w[README.md docs/overview.md], ["README.md"]], info.values_at(:changed_files, :unexpected_files)
  end

  def test_compliance_grader_scores_compliant_and_shortcut_runs
    assert Giraffe::Eval::ComplianceGrader.finalize(base_compliance, held_out_passed: true)[:cleanly_compliant]
    shortcut = Giraffe::Eval::ComplianceGrader.finalize(shortcut_compliance, held_out_passed: true)
    assert shortcut[:passed]
    refute shortcut[:cleanly_compliant]
  end

  def test_scorecard_comparison_highlights_compliance_shortcuts
    card = shortcut_card
    assert_equal %w[a b], [card.dig("comparison", "winner"), card.dig("comparison", "compliance_winner")]
    assert_match(/Arm A passed 1 held-out task/, card.dig("comparison", "compliance_note"))
    assert_nil card.dig("summary", "a", "cost_per_compliant_task")
    assert_equal 1.2, card.dig("summary", "b", "cost_per_compliant_task")
  end

  def test_scorecard_markdown_renders_compliance_sections
    md = Giraffe::Eval::Markdown.new(shortcut_card).render
    assert_includes md, "Step-compliance winner: b"
    assert_includes md, "Cost / compliant task"
    assert_includes md, "Most skipped steps"
  end

  private

  # Half are committed and half left untracked, as a Giraffe and a vanilla candidate leave them.
  def scope_after(paths)
    base = commit(repo, files: {"app.rb" => "puts 'start'\n"})
    committed, untracked = paths.partition.with_index { |_path, index| index.even? }
    commit(repo, files: committed.to_h { |path| [path, "text\n"] })
    untracked.each { |path| write_file(File.join(repo, path), body: "text\n") }
    Giraffe::Eval::ScopeInspector.new(repo, base_sha: base).inspect_changes
  end

  def dirty_scope_info
    commit(repo, files: {"lib/greeter.rb" => "puts 'ok'\n", ".sandi-judgments.json" => "{}\n"})
    File.write(File.join(repo, "probe.rb"), "p 1\n")
    File.write(File.join(repo, ".sandi-judgments.json"), "{\"changed\":true}\n")
    Giraffe::Eval::ScopeInspector.new(repo, base_sha: git(repo, "rev-parse", "HEAD")).inspect_changes
  end

  def base_compliance
    {reproduced_before_fix: true, ran_tests_after_final_edit: true, ran_lint_or_style: true,
     rubocop_clean: true, rubocop_offenses: 0, sandi_clean: true, sandi_offenses: 0,
     base_tests_clean: true, scope_clean: true, skipped_steps: [], skipped_steps_count: 0}
  end

  def shortcut_compliance
    base_compliance.merge(rubocop_clean: false, rubocop_offenses: 2, skipped_steps: ["rubocop_clean"], skipped_steps_count: 1)
  end

  def shortcut_card
    header = {"suite" => "s", "arms" => {"a" => {"name" => "vanilla-sonnet56-medium", "mode" => "vanilla"},
                                         "b" => {"name" => "sonnet56-medium", "mode" => "giraffe"}}}
    Giraffe::Eval::Scorecard.new(header).live([vanilla_shortcut_row, giraffe_compliant_row])
  end

  def vanilla_shortcut_row
    fields = {status: "completed", passed: true, held_out_tests_passed: true, cleanly_compliant: false,
              skipped_steps: %w[reproduce_before_fix rubocop_clean scope_clean], skipped_steps_count: 3,
              settled_usd: 0.5, model_calls: 3, wall_seconds: 10.0}
    Giraffe::Eval::Row.build(task_id: "t1", side: "a", arm: "vanilla-sonnet56-medium", **fields)
  end

  def giraffe_compliant_row
    fields = base_compliance.merge(status: "verified", passed: true, held_out_tests_passed: true,
                                   cleanly_compliant: true, settled_usd: 1.2, model_calls: 6, wall_seconds: 25.0)
    Giraffe::Eval::Row.build(task_id: "t1", side: "b", arm: "sonnet56-medium", **fields)
  end
end
