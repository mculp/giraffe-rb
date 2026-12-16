# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/build_interruptions"

class BuildInterruptionsTest < Minitest::Test
  # Mirrors Run#checkpoint_entry over an in-memory state.
  class FakeRun
    attr_reader :state

    def initialize = @state = {"runtime" => {"calls" => {"c1" => {"status" => "error_max_turns"}}}}

    def checkpoint_entry(section, key:, value:)
      runtime = state.fetch("runtime")
      @state = state.merge("runtime" => runtime.merge(section => runtime.fetch(section, {}).merge(key => value)))
    end
  end

  KEY = "build:1:S3"

  def setup
    @fixture_run = FakeRun.new
    @log = Giraffe::BuildInterruptions.new(fixture_run)
  end

  def test_records_an_open_interruption
    log.open!(KEY, head: "abc", reason: "max_turns", edits: {"modified" => ["a.rb"], "untracked" => ["b.rb"]})
    assert_equal({"unit_key" => KEY, "head" => "abc", "reason" => "max_turns", "modified" => ["a.rb"],
                  "untracked" => ["b.rb"], "status" => "open"}, log.open(KEY))
  end

  def test_resolution_replaces_only_its_key_and_keeps_the_record
    log.open!(KEY, head: "abc", reason: "questions")
    log.open!("build:1:S4", head: "abc", reason: "questions")
    log.resolve!(KEY, action: "kept", resume: 2)
    assert_resolution
  end

  private def assert_resolution
    assert_nil log.open(KEY)
    assert_equal "resolved", log.interruption(KEY)["status"]
    assert_equal "kept", log.interruption(KEY)["action"]
    assert_equal "open", log.interruption("build:1:S4")["status"]
  end

  def test_grants_accumulate_without_touching_calls
    before = Marshal.load(Marshal.dump(fixture_run.state["runtime"]["calls"]))
    log.grant_turns!(KEY, amount: 10, resume: 1)
    log.grant_turns!(KEY, amount: 5, resume: 2)
    assert_grants
    assert_equal before, fixture_run.state["runtime"]["calls"]
  end

  private def assert_grants
    grant = log.turn_grant(KEY)
    assert_equal 15, grant["amount"]
    assert_equal [1, 2], grant["grants"].map { |entry| entry["resume"] }
  end

  def test_rejects_bad_input
    assert_raises(Giraffe::Error) { log.grant_turns!(KEY, amount: 0, resume: 1) }
    assert_raises(Giraffe::Error) { log.open!(KEY, head: "a", reason: "crash") }
    assert_raises(Giraffe::Error) { log.resolve!(KEY, action: "kept") }
  end

  private

  attr_reader :log, :fixture_run
end
