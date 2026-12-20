# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/cli_options"

# How `giraffe resume` reads --keep-edits, --discard-edits and --extra-turns, before any run is touched.
class CliResumeFlagsTest < Minitest::Test
  def parsed(*args)
    Giraffe::CliOptions.new(args).parse.options
  end

  def refusal(*args) = assert_raises(Giraffe::Error) { parsed(*args) }.message

  def test_resume_reads_each_recovery_flag
    assert_equal true, parsed("resume", "run.jsonl", "--keep-edits")[:keep_edits]
    assert_equal true, parsed("resume", "run.jsonl", "--discard-edits")[:discard_edits]
    assert_equal 25, parsed("resume", "run.jsonl", "--extra-turns", "25")[:extra_turns]
    assert_equal 200, parsed("resume", "run.jsonl", "--extra-turns", "200")[:extra_turns]
    assert_empty parsed("resume", "run.jsonl").keys & %i[keep_edits discard_edits extra_turns]
  end

  def test_keeping_and_discarding_together_is_refused
    assert_equal "--keep-edits and --discard-edits cannot be used together", refusal("resume", "run.jsonl", "--keep-edits", "--discard-edits")
  end

  def test_extra_turns_must_be_a_positive_integer_within_the_cap
    ["0", "-4"].each { |value| assert_equal "--extra-turns must be a positive integer", refusal("resume", "run.jsonl", "--extra-turns", value) }
    assert_match(/above 200/, refusal("resume", "run.jsonl", "--extra-turns", "201"))
    assert_raises(OptionParser::ParseError) { parsed("resume", "run.jsonl", "--extra-turns", "many") }
  end

  def test_recovery_flags_belong_to_resume_alone
    assert_equal "--keep-edits requires resume", refusal("answer", "run.jsonl", "--keep-edits")
    assert_equal "--discard-edits requires resume", refusal("approve", "run.jsonl", "--discard-edits")
    assert_equal "--extra-turns requires resume", refusal("cancel", "run.jsonl", "--extra-turns", "5")
  end

  def test_max_model_calls_is_read_in_both_forms_within_range
    [1, 120, 500].each do |n|
      assert_equal n, parsed("resume", "--max-model-calls", n.to_s, "run.jsonl")[:max_model_calls]
      assert_equal n, parsed("resume", "--max-model-calls=#{n}", "run.jsonl")[:max_model_calls]
    end
  end

  def test_max_model_calls_outside_the_range_is_refused
    ["0", "-1"].each { |v| assert_equal "--max-model-calls must be a positive integer", refusal("resume", "--max-model-calls", v, "run.jsonl") }
    assert_equal "--max-model-calls cannot exceed 500", refusal("resume", "--max-model-calls", "501", "run.jsonl")
    assert_raises(OptionParser::ParseError) { parsed("resume", "--max-model-calls", "abc", "run.jsonl") }
  end

  def test_max_model_calls_belongs_to_resume_alone
    %w[status start answer].each do |command|
      assert_equal "--max-model-calls requires resume", refusal(command, "--max-model-calls", "5", "run.jsonl")
    end
  end

  def test_max_build_attempts_messages_are_unchanged
    assert_equal "--max-build-attempts must be a positive integer", refusal("resume", "--max-build-attempts", "0", "run.jsonl")
    assert_equal "--max-build-attempts cannot exceed 20", refusal("resume", "--max-build-attempts", "21", "run.jsonl")
  end
end
