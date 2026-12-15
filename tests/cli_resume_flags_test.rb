# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/cli"

# How `giraffe resume` reads --keep-edits, --discard-edits and --extra-turns, before any run is touched.
class CliResumeFlagsTest < Minitest::Test
  def parsed(*args)
    cli = Giraffe::Cli.new(args)
    cli.send(:parse)
    cli.instance_variable_get(:@options)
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
end
