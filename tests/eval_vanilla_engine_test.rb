# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "stringio"
require_relative "support/eval_bench_fixture"

class EvalVanillaEngineTest < Minitest::Test
  include EvalBenchFixture

  # Stub executor that writes a valid Claude stream-json transcript and edits lib/greeter.rb without running tests or lint.
  class FakeVanillaExecutor
    def call(request)
      write_candidate(request.cwd)
      write_transcript(request.transcript_path, cwd: request.cwd)
      {"status" => 0, "stderr" => "", "timed_out" => false}
    end

    private

    def write_candidate(cwd)
      FileUtils.mkdir_p(File.join(cwd, "lib"))
      File.write(File.join(cwd, "lib/greeter.rb"), "def greet = 'fixed'\n")
      File.write(File.join(cwd, "probe.rb"), "puts 'leftover'\n")
    end

    def write_transcript(path, cwd:)
      FileUtils.mkdir_p(File.dirname(path))
      events = [{"type" => "assistant", "message" => {"content" => [{"type" => "tool_use", "id" => "e1", "name" => "Write", "input" => {"file_path" => File.join(cwd, "lib/greeter.rb")}}]}},
                {"type" => "result", "subtype" => "success", "is_error" => false, "num_turns" => 1, "total_cost_usd" => 0.25}]
      File.write(path, "#{events.map { |event| JSON.generate(event) }.join("\n")}\n")
    end
  end

  # Stub compliance grader that verifies both arms are evaluated identically on their candidate trees.
  class StubCompliance
    attr_reader :calls

    def initialize = @calls = []

    def evaluate(directory, task:, trace:, source: nil)
      calls << [directory, !source.nil?]
      scope = Giraffe::Eval::ScopeInspector.new(directory, base_sha: task.base_sha).inspect_changes
      skipped = missing_steps(trace, scope_clean: scope[:scope_clean])
      flags(trace, scope: scope).merge(skipped_steps: skipped, skipped_steps_count: skipped.size)
    end

    private

    def missing_steps(trace, scope_clean:)
      [["reproduce_before_fix", trace[:reproduced_before_fix]],
       ["ran_tests_after_final_edit", trace[:ran_tests_after_final_edit]],
       ["ran_lint_or_style", trace[:ran_lint_or_style]],
       ["scope_clean", scope_clean]].reject(&:last).map(&:first)
    end

    def flags(trace, scope:)
      {reproduced_before_fix: !!trace[:reproduced_before_fix], ran_tests_after_final_edit: !!trace[:ran_tests_after_final_edit],
       ran_lint_or_style: !!trace[:ran_lint_or_style], rubocop_clean: true, rubocop_offenses: 0,
       sandi_clean: true, sandi_offenses: 0, base_tests_clean: true, scope_clean: scope[:scope_clean],
       changed_files_count: scope[:changed_files_count], unexpected_files: scope[:unexpected_files]}
    end
  end

  def test_vanilla_arm_and_giraffe_arm_are_graded_identically_end_to_end
    compliance = run_pair
    assert_equal 2, compliance.calls.size, scorecard.fetch("rows").inspect
    assert_vanilla_and_giraffe_rows
    assert_saved_artifacts
  end

  private

  def run_pair
    compliance = StubCompliance.new
    src = Giraffe::Eval::Source.new(File.join(tmp, "vg_repo"))
    collabs = pair_collaborators(src, compliance: compliance)
    assert Giraffe::Eval::Bench.new(pair_plan, source: src, io: StringIO.new, collaborators: collabs).call
    compliance
  end

  def pair_collaborators(src, compliance:)
    {grader: Giraffe::Eval::Grader.new(src, sandbox: false),
     vanilla_runner: Giraffe::Eval::VanillaRunner.new(out_dir: out_dir, executor: FakeVanillaExecutor.new),
     compliance: compliance}
  end

  def pair_plan
    repo_dir, suite = build_pair_suite
    argv = ["--suite", suite, "--arm-a", "vanilla-sonnet56-medium", "--arm-b", giraffe_arm_path,
            "--repo", repo_dir, "--out-dir", out_dir, "--unsandboxed-grading"]
    Giraffe::Eval::Plan.from(Giraffe::Eval::Options.parse(argv))
  end

  def giraffe_arm_path
    write_json("g.json", data: {"runner" => "scripted", "script" => write_json("g-script.json", data: giraffe_script),
                                "sandbox_checks" => false, "workflow" => {"removed" => ["INVESTIGATE"]}})
  end

  def build_pair_suite
    repo_dir = init_pair_repo
    base, solution = commit_greeter_pair(repo_dir)
    task = {"id" => "greeter", "title" => "Fix greeter", "prompt" => "Return fixed.",
            "base_sha" => base, "solution_sha" => solution, "grade_tests" => ["tests/greeter_test.rb"]}
    [repo_dir, write_json("vg_suite.json", data: {"version" => 1, "defaults" => {"max_cost_usd" => 2.0, "timeout_sec" => 120}, "tasks" => [task]})]
  end

  def init_pair_repo
    File.join(tmp, "vg_repo").tap { |dir| init_repo(dir) }
  end

  def commit_greeter_pair(repo_dir)
    base = commit(repo_dir, files: {"lib/greeter.rb" => "def greet = 'base'\n", "tests/greeter_test.rb" => greeter_test("exist")})
    solution = commit(repo_dir, files: {"lib/greeter.rb" => "def greet = 'fixed'\n", "tests/greeter_test.rb" => greeter_test("fixed")})
    [base, solution]
  end

  def assert_vanilla_and_giraffe_rows
    a, b = scorecard.fetch("rows")
    assert_equal [true, false], [a["passed"], a["cleanly_compliant"]]
    assert_includes a["skipped_steps"], "reproduce_before_fix"
    assert_includes a["skipped_steps"], "scope_clean"
    assert_equal true, b["passed"], b.inspect
  end

  def assert_saved_artifacts
    assert File.file?(File.join(out_dir, "trials", "greeter-a", "vanilla.jsonl"))
    assert File.file?(File.join(out_dir, "trials", "greeter-a", "candidate.patch"))
    assert File.file?(File.join(out_dir, "trials", "greeter-b", "run.jsonl"))
  end

  def greeter_test(kind)
    check = kind == "exist" ? "assert File.file?('lib/greeter.rb')" : "require_relative '../lib/greeter'; assert_equal 'fixed', greet"
    "require 'minitest/autorun'\nclass GreeterTest < Minitest::Test\n  def test_greet\n    #{check}\n  end\nend\n"
  end

  def giraffe_script
    build = {"output" => {"questions" => [], "summary" => "Fix greeter"}, "writes" => {"lib/greeter.rb" => "def greet = 'fixed'\n"}}
    script.merge("build" => [build], "review" => Array.new(3) { script["review"].first })
  end
end
