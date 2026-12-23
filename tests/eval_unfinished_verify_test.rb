# frozen_string_literal: true

require_relative "support/harness_fixture"
require_relative "../lib/giraffe/eval/giraffe_trace"
require_relative "../lib/giraffe/eval/trace_analyzer"

# A trial is credited with the checks VERIFY finished on its final commit, though VERIFY itself never finished.
class EvalUnfinishedVerifyTest < Minitest::Test
  include HarnessFixture

  CHECKS = "verify_checks_cache"
  TEST = "tests/greeting_test.rb"
  PASSING = "require 'minitest/autorun'\nclass GreetingTest < Minitest::Test\n  def test_it = assert(true)\nend\n"
  STYLES = %w[rubocop sandi].map { |tool| [RbConfig.ruby, "-e", "exit 0", tool] }.freeze

  def test_checks_that_passed_before_a_pause_are_credited
    run = paused_run
    assert_equal "waiting_for_answers", run.state["status"]
    assert_equal [true, true], credited(run)
  end

  def test_the_checks_are_read_from_a_delta_encoded_journal
    run = paused_run
    rows = File.readlines(run.path.sub(".jsonl", ".state.jsonl")).map { |line| JSON.parse(line) }
    refute rows.last.key?("runtime"), "the last row is a delta"
    refute(rows.any? { |row| row.dig("runtime", CHECKS) }, "no full row holds the checks")
    assert_equal [true, true], credited(run)
  end

  def test_checks_of_an_earlier_commit_are_not_credited
    run = paused_run
    entry = run.state.dig("runtime", CHECKS).values.first
    run.checkpoint(CHECKS, value: {"a" * 40 => entry})
    assert_equal [false, false], credited(run)
  end

  def test_only_checks_recorded_as_passing_are_credited
    run = paused_run
    candidate, entry = run.state.dig("runtime", CHECKS).first
    test, *styles = entry["results"]
    run.checkpoint(CHECKS, value: {candidate => entry.merge("results" => [test.merge("exit_code" => 1), *styles.map { |style| style.except("exit_code") }])})
    assert_equal [false, false], credited(run)
  end

  # The open BUILD may have edited the commit the kept checks ran on.
  def test_a_build_opened_after_the_checks_leaves_them_uncredited
    run = paused_run
    reopened = run.events + [{"e" => "node", "phase" => "start", "node" => "BUILD", "attempt_id" => "b2"}]
    run.define_singleton_method(:events) { reopened }
    assert_equal [false, false], flags(Giraffe::Eval::TraceAnalyzer.new(Giraffe::Eval::GiraffeTrace.new(run).events).summary)
  end

  def test_a_finished_verify_counts_its_checks_once
    run = start(checks: [[RbConfig.ruby, TEST]], lint: STYLES, workflow: {"finish" => "VERIFY"}, spec_command: [RbConfig.ruby, "{spec}"])
    execute(run, data: build_script.merge("spec_audit" => [spec_audit]))
    assert_equal "verified", run.state["status"]
    assert_equal 3, Giraffe::Eval::GiraffeTrace.events(run.path).count { |event| event[:kind] == :check }
  end

  private

  def paused_run
    start(checks: [[RbConfig.ruby, TEST]], lint: STYLES, workflow: {"finish" => "VERIFY"}).tap do |run|
      execute(run, data: build_script.tap { |data| data["triage"][0]["ui"] = true })
    end
  end

  def build_script = script.tap { |data| data["build"][0]["writes"][TEST] = pinned_test }

  def pinned_test = PASSING.sub("assert(true)", "assert_includes(File.read('app.rb'), 'fixed')")

  def spec_audit
    patch = "diff --git a/app.rb b/app.rb\n--- a/app.rb\n+++ b/app.rb\n@@ -1 +1 @@\n-puts 'fixed'\n+puts 'broken'\n"
    {"questions" => [], "specs" => [{"ref" => "#{TEST}:3", "behavior" => "The greeting is the requested one", "classes" => [], "patch" => patch}]}
  end

  def credited(run) = flags(Giraffe::Eval::TraceAnalyzer.from_giraffe(run.path))
  def flags(summary) = summary.values_at(:ran_tests_after_final_edit, :ran_lint_or_style)
end
