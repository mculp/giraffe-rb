# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/runners/claude"
require_relative "../lib/giraffe/runners/task"
require_relative "../lib/pr_graph/metrics/usage"
require_relative "support/core_claude_fixture"

class ClaudeModelTest < Minitest::Test
  def test_tier_is_independent_of_version_and_date
    %w[opus sonnet haiku].each do |tier|
      names = [tier, "claude-#{tier}-5-6", "claude-#{tier}-5-6-20261201", "claude-#{tier}-4-10[1m]", "claude-3-5-#{tier}-20241022"]
      names.each { |name| assert_equal tier, PrGraph::ClaudeModel.new(name).tier, name }
    end
    assert_nil PrGraph::ClaudeModel.new("unrelated-opus-5").tier
  end

  def test_metrics_price_fresh_input_output_both_cache_lifetimes_and_hits
    %w[opus claude-opus-5-6 claude-opus-5-6-20261201].each { |id| assert_in_delta 37.2, price(id), 1e-8 }
    %w[sonnet claude-sonnet-5-6 claude-sonnet-5-6-20261201].each { |id| assert_in_delta 18.6, price(id), 1e-8 }
  end

  def test_older_models_keep_their_own_rates
    assert_in_delta 46.75, price("claude-opus-4-6"), 1e-8
    assert_in_delta 140.25, price("claude-opus-4-1"), 1e-8
    assert_in_delta 28.05, price("claude-sonnet-4-6"), 1e-8
    assert_in_delta 9.35, price("claude-haiku-4-5-20251001"), 1e-8
    assert_in_delta 7.48, price("claude-3-5-haiku-20241022"), 1e-8
  end

  def test_legacy_and_regional_ids_still_resolve
    assert_in_delta 28.05, price("claude-3-7-sonnet-20250219"), 1e-8
    assert_in_delta 37.2, price("us.anthropic.claude-opus-5-6-v1:0"), 1e-8
  end

  def test_haiku_uses_total_prompt_length_including_cache_reads
    assert_in_delta 0.01, report("haiku", "input" => 100_000)[:cost], 1e-8
    assert_in_delta 0.05000005, report("haiku", "input" => 100_000, "cache_read" => 1)[:cost], 1e-8
  end

  def test_haiku_metrics_use_individual_request_boundaries
    event = {"e" => "usage", "model" => "haiku", "calls" => 1, "input" => 60_000}
    assert_in_delta 0.012, PrGraph::Metrics::Usage.new([event, event]).by_node.first[:cost], 1e-8
    combined = event.merge("calls" => 2, "input" => 120_000)
    assert_equal ["haiku"], PrGraph::Metrics::Usage.new([combined]).by_node.first[:unpriced]
  end

  def test_metrics_flag_unknown_models_but_honor_charged_cents
    assert_equal ["custom-sonnet"], report("custom-sonnet", "input" => 40)[:unpriced]
    charged = report("custom-sonnet", "input" => 40, "charged_cents" => 12)
    assert_equal [0.12, []], charged.values_at(:cost, :unpriced)
    assert_equal 0.0, report("opus", "input" => 40, "charged_cents" => 0)[:cost]
  end

  private

  def price(id)
    report(id, "input" => 1_000_000, "output" => 1_000_000, "cache_read" => 1_000_000,
               "cache_w5" => 1_000_000, "cache_w1" => 1_000_000)[:cost]
  end

  def report(id, **fields)
    PrGraph::Metrics::Usage.new([fields.merge("e" => "usage", "model" => id, "calls" => 1)]).by_node.first
  end
end

class ClaudeEffortTest < Minitest::Test
  include CoreClaudeFixture

  def test_each_supported_level_reaches_both_models_exactly_once
    %w[claude-opus-5-6 claude-sonnet-5-6].product(%w[low medium high xhigh max]).each do |id, level|
      line = argv_after(model: "#{id}[#{level}]")
      assert_equal ["--model", id, "--effort", level], line.last(4)
      assert_equal 1, line.count("--effort")
    end
  end

  def test_step_and_task_override_the_complete_model_selection
    settings = config.merge("model" => "sonnet[low]", "models" => {"review" => "claude-opus-5-6-20261201[high]"})
    assert_equal ["--model", "sonnet", "--effort", "low"], argv_after(settings: settings, step: "build").last(4)
    assert_equal ["--model", "claude-opus-5-6-20261201", "--effort", "high"], argv_after(settings: settings).last(4)
    assert_equal ["--model", "haiku"], argv_after(settings: settings, model: "haiku").last(2)
  end

  def test_profile_effort_wins_and_context_suffix_survives
    profile = Giraffe::Runners::ToolProfile.new(effort: "medium")
    assert_equal ["--model", "opus[1m]", "--effort", "medium"], argv_after(model: "opus[1m][low]", profile: profile).last(4)
    assert_equal ["--model", "claude-opus-4-6[1m]"], argv_after(model: "claude-opus-4-6[1m]").last(2)
  end

  def test_explicit_provider_ids_pass_through_unchanged
    id = "us.anthropic.claude-opus-5-6-v1:0"
    assert_equal ["--model", id], argv_after(model: id).last(2)
  end

  def test_bad_names_and_unsupported_effort_fail_before_a_paid_call
    ["", "--bad", "opus --tools Bash", "opus[extreme]", "claude-haiku-4-5[low]", "claude-sonnet-4-6[xhigh]"].each do |name|
      assert_raises(Giraffe::Error) { call(success, model: name) }
      assert_empty command.requests
    end
  end
end
