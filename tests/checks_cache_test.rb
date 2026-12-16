# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/steps"

class ChecksCacheTest < Minitest::Test
  FakeRun = Struct.new(:config, :state) do
    def checkpoint(key, value:)
      state.fetch("runtime")[key] = value
    end
  end

  def run_with(config = {})
    FakeRun.new({"checks" => [["a"]], "lint" => [], "sandbox_checks" => [], "check_timeout" => 5}.merge(config), {"runtime" => {}})
  end

  def cache(run) = Giraffe::Steps::Verify::ChecksCache.new(run)

  def test_passing_results_are_reused_for_the_same_candidate_and_settings
    run = run_with
    results = [{"exit_code" => 0}]
    cache(run).store("abc", results: results)
    assert_equal results, cache(run).fetch("abc")
  end

  def test_a_different_candidate_or_settings_miss
    run = run_with
    cache(run).store("abc", results: [{"exit_code" => 0}])
    assert_nil cache(run).fetch("def")
    run.config["check_timeout"] = 9
    assert_nil cache(run).fetch("abc")
  end

  def test_failures_are_never_stored
    run = run_with
    cache(run).store("abc", results: [{"exit_code" => 0}, {"exit_code" => 1}])
    assert_nil cache(run).fetch("abc")
    assert_empty run.state["runtime"]
  end

  def test_a_change_to_unsandboxed_checks_misses
    run = run_with
    cache(run).store("abc", results: [{"exit_code" => 0}])
    run.config["unsandboxed_checks"] = [%w[a]]
    assert_nil cache(run).fetch("abc")
  end

  def test_storing_a_new_candidate_evicts_the_previous_one
    run = run_with
    second = replace_cached_candidate(run: run)
    assert_equal ["def"], run.state["runtime"][Giraffe::Steps::Verify::ChecksCache::SECTION].keys
    assert_nil cache(run).fetch("abc")
    assert_equal second, cache(run).fetch("def")
  end

  private def replace_cached_candidate(run:)
    first = [{"exit_code" => 0, "excerpt" => "first"}]
    second = [{"exit_code" => 0, "excerpt" => "second"}]
    cache(run).store("abc", results: first)
    cache(run).store("def", results: second)
    second
  end
end
