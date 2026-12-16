# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/checks/sandi_status"

class SandiStatusTest < Minitest::Test
  def test_a_passing_ratchet_reports_raw_offenses_and_rule_four_files
    output = PASSING_REPORT
    assert_equal({"exit_code" => 0, "raw_offenses" => 3, "baseline_limit" => 6, "rule4_files" => 2,
                  "delta_vs_base" => -3, "ratchet_active" => true, "tighten_available" => true,
                  "summary" => "Sandi: 3 raw offenses (-3 vs baseline 6, target 0; ratchet active)"},
                 Giraffe::SandiStatus.read(output, exit_code: 0))
  end

  PASSING_REPORT = <<~REPORT.freeze
      offenses: 3 (ClassLength 1, MethodLength 2) in 2 of 9 files
      entry points over 1 constant (rule 4): scripts/a.rb 4, scripts/b.rb 2
      improved: lib/a.rb MethodLength 5 -> 2
      improved: scripts/b.rb Constants 3 -> 2
      ok: no count rose above the baseline
    REPORT

  def test_a_failed_ratchet_keeps_the_count_that_rose
    output = FAILING_REPORT
    assert_equal({"exit_code" => 1, "raw_offenses" => 1, "baseline_limit" => 0, "rule4_files" => 0,
                  "delta_vs_base" => 1, "ratchet_active" => false, "tighten_available" => false,
                  "summary" => "Sandi: 1 raw offense (+1 vs baseline 0, target 0; target 0)"},
                 Giraffe::SandiStatus.read(output, exit_code: 1))
  end

  FAILING_REPORT = <<~REPORT.freeze
      offenses: 1 (MethodLength 1) in 1 of 9 files
      entry points over 1 constant (rule 4): none
      worse: lib/a.rb MethodLength 0 -> 1
      FAILED: a count rose above the baseline, which only shrinks
    REPORT

  def test_missing_and_truncated_reports_do_not_claim_zero_offenses_or_baseline
    assert_equal({"exit_code" => 2}, Giraffe::SandiStatus.read("Could not count", exit_code: 2))
    partial = "offenses: 7 (MethodLength 7) in 1 of 9 files\nentry points over 1 constant (rule 4): s"
    assert_equal({"exit_code" => 0, "raw_offenses" => 7}, Giraffe::SandiStatus.read(partial, exit_code: 0))
  end
end
