# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/pr_graph/github/check_logs"

class CheckLogsTest < Minitest::Test
  PREFIX = "test\tRun bin/test\t2026-01-01T00:00:00.0000000Z "
  CHECK = { "details_url" => "https://github.com/acme/app/actions/runs/555/job/1" }.freeze
  Transport = Struct.new(:log) do
    def capture(*) = log
    def get(*) = {}
  end

  def fetch(log, max_bytes: PrGraph::GitHub::CheckLogs::MAX_BYTES)
    PrGraph::GitHub::CheckLogs.new(Transport.new(log), max_bytes: max_bytes).fetch(repo: "acme/app", check: CHECK)
  end

  def suite_lines(count, prefix: "")
    Array.new(count) { |i| "#{prefix}GIRAFFE_TEST_SUITE tests/suite_#{i}_test.sh 0 12 0 0 0" }
  end

  def assert_bounded(result, max:)
    assert_operator result.bytesize, :<=, max
    assert_predicate result, :valid_encoding?
  end

  def bin_test_log
    head = ["== tests/foo_test.rb", "1) Failure:", "FooTest#test_size [tests/foo_test.rb:42]:",
            "Expected 500992 to be < 500000."].map { |l| PREFIX + l }
    (head + suite_lines(120, prefix: PREFIX) + ["#{PREFIX}FAILED: tests/foo_test.rb"]).join("\n")
  end

  EXPECTED_IN_ORDER = ["== tests/foo_test.rb", "tests/foo_test.rb:42", "Expected 500992 to be < 500000.",
                       "tests/suite_119_test.sh", "FAILED: tests/foo_test.rb"].freeze

  def test_prefixed_minitest_failure_survives_with_tail_summary
    result = fetch(bin_test_log)
    assert_bounded result, max: 12_000
    positions = EXPECTED_IN_ORDER.map { |part| result.index(part) }
    assert_equal EXPECTED_IN_ORDER.size, positions.compact.size
    assert_equal positions.sort, positions
  end

  def test_ansi_colored_markers_from_several_tools
    ["\e[31mFailure/Error:\e[0m expect(a).to eq(b)", "\e[1m● Suite › case\e[0m",
     "\e[31mlib/a.rb:3:5: C:\e[0m Style/Foo: bad"].each do |marker|
      log = (["spec/a_spec.rb:9", marker] + suite_lines(600)).join("\n")
      assert_includes fetch(log), marker
    end
  end

  BOOM_HEAD = "1) Failure:\nExpected boom\n"

  def test_log_at_limit_is_unchanged
    fits = BOOM_HEAD + ("x" * (200 - BOOM_HEAD.bytesize))
    assert_equal fits, fetch(fits, max_bytes: 200)
  end

  def test_oversized_small_budget_log_keeps_its_failure
    over = fetch("#{BOOM_HEAD}#{'y' * 50}\n#{'x' * 400}", max_bytes: 200)
    assert_includes over, "Expected boom"
    assert_bounded over, max: 200
  end

  def test_no_markers_falls_back_to_tail
    result = fetch((suite_lines(600) + ["last line"]).join("\n"))
    assert result.start_with?(PrGraph::GitHub::CheckLogs::TRUNCATED)
    assert result.end_with?("last line")
    assert_bounded result, max: 12_000
  end

  def test_passing_lines_are_not_markers
    log = (["ok 1", "PASS a", "== section", "0 failures, 0 errors"] + suite_lines(600)).join("\n")
    assert fetch(log).start_with?(PrGraph::GitHub::CheckLogs::TRUNCATED)
    refute_includes fetch(log), "PASS a"
  end

  def test_secrets_are_redacted_in_window_and_tail
    secret = "ghp_#{'a1B2' * 9}"
    log = (["1) Failure:", "token #{secret}"] + suite_lines(600) + ["tail #{secret}"]).join("\n")
    result = fetch(log)
    refute_includes result, secret
    assert_includes result, "[REDACTED]"
  end

  def test_multibyte_and_small_budgets_stay_bounded
    line = "日本語のテスト Failure: ✗ é"
    log = (["1) Failure:"] + Array.new(300) { line }).join("\n")
    [200, 50, 30, 10, 1].each { |max| assert_bounded fetch(log, max_bytes: max), max: max }
  end

  def test_huge_run_of_marker_lines_is_bounded_and_fast
    log = (["Offenses:"] + Array.new(20_000) { |i| "lib/a.rb:#{i}:1: C: Style/Foo: bad" }).join("\n")
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = fetch(log)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 5
    assert_bounded result, max: 12_000
  end
end
