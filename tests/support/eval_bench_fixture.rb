# frozen_string_literal: true

require "fileutils"
require "open3"
require_relative "harness_fixture"
require_relative "../../lib/giraffe/eval/cli"

# A two-commit repository with one pinned task, scripted arms and an isolated TMPDIR to find leftovers in.
module EvalBenchFixture
  include HarnessScenarioFixture

  ROOT = File.expand_path("../..", __dir__)

  def setup
    @tmp = File.realpath(Dir.mktmpdir("eval-bench-test-"))
    @old_tmpdir = ENV["TMPDIR"]
    ENV["TMPDIR"] = FileUtils.mkdir_p(File.join(tmp, "t")).first
  end

  def teardown
    ENV["TMPDIR"] = old_tmpdir
    FileUtils.rm_rf(tmp)
  end

  private

  attr_reader :old_tmpdir, :tmp

  def leftovers = Dir.children(File.join(tmp, "t")).grep(/\Agiraffe-eval-/)
  def source = Giraffe::Eval::Source.new(repo)
  def out_dir = File.join(tmp, "out")
  def scorecard = JSON.parse(File.read(File.join(out_dir, "scorecard.json")))
  def places = {"repo" => repo, "runs_dir" => File.join(tmp, "runs"), "base" => base_sha, "store" => "local",
                "spec_command" => ["ruby", "{spec}"], "checks" => [["true"]]}

  def pins = @pins ||= build_repo(File.join(tmp, "source"))
  def repo = pins.fetch(:repo)
  def base_sha = pins.fetch(:base)
  def solution_sha = pins.fetch(:solution)

  def build_repo(path)
    init_repo(path)
    base = commit(path, files: {"app.rb" => "puts 'base'\n", "tests/greeting_test.rb" => greeting_test("exist")})
    solution = commit(path, files: {"app.rb" => "puts 'fixed'\n", "tests/greeting_test.rb" => greeting_test("fixed")})
    {repo: path, base: base, solution: solution}
  end

  def init_repo(path)
    git(tmp, "init", "-q", "-b", "main", path)
    [%w[user.name Bench], %w[user.email bench@example.test], %w[commit.gpgsign false]].each { |pair| git(path, "config", *pair) }
  end

  def greeting_test(kind)
    check = kind == "exist" ? "assert File.file?('app.rb')" : "assert_includes File.read('app.rb'), 'fixed'"
    "require 'minitest/autorun'\nclass GreetingTest < Minitest::Test\n  def test_greeting\n    #{check}\n  end\nend\n"
  end

  def commit(path, files:)
    files.each { |name, body| write_file(File.join(path, name), body: body) }
    git(path, "add", ".")
    git(path, "commit", "-q", "-m", "commit")
    git(path, "rev-parse", "HEAD")
  end

  def write_file(path, body:)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
  end

  def git(cwd, *args)
    out, status = Open3.capture2e("git", *args, chdir: cwd)
    raise out unless status.success?
    out.strip
  end

  def suite_data
    task = {"id" => "greet", "title" => "Show the requested greeting", "prompt" => "Show fixed.",
            "base_sha" => base_sha, "solution_sha" => solution_sha, "grade_tests" => ["tests/greeting_test.rb"]}
    {"version" => 1, "defaults" => {"max_cost_usd" => 2.0, "timeout_sec" => 120}, "tasks" => [task]}
  end

  def write_json(name, data:)
    File.join(tmp, name).tap { |path| File.write(path, JSON.generate(data)) }
  end

  def arm_file(name, overrides:) = write_json("#{name}.json", data: overrides)

  def scripted_arm(name, greeting:, answers: {})
    script_file = write_json("#{name}-script.json", data: scripted_answers(greeting).merge(answers))
    arm_file(name, overrides: {"runner" => "scripted", "script" => script_file, "sandbox_checks" => false,
                               "workflow" => {"removed" => ["INVESTIGATE"]}})
  end

  def scripted_answers(greeting)
    build = {"output" => {"questions" => [], "summary" => "Updated greeting"}, "writes" => {"app.rb" => "puts '#{greeting}'\n"}}
    script.merge("build" => [build], "review" => Array.new(3) { script["review"].first })
  end

  def bench(*args, suite: write_json("suite.json", data: suite_data))
    Giraffe::Eval::Cli.call(["--repo", repo, "--suite", suite, "--out-dir", out_dir, "--unsandboxed-grading", *args], io: StringIO.new)
  end

  def capture_refusal
    code = nil
    capture_io { code = yield }
    code
  end
end
