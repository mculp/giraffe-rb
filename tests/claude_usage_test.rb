# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/runners/claude"
require_relative "../lib/giraffe/runners/task"
require_relative "support/core_claude_fixture"

class ClaudeUsageTest < Minitest::Test
  include CoreClaudeFixture

  OPUS = "claude-opus-5-6-20261201"
  SONNET = "claude-sonnet-5-6"

  def test_opus_and_sonnet_bills_from_token_counters_alone
    opus = bill(OPUS => counts(output: 35, writes: 727))
    sonnet = bill(SONNET => counts(output: 104, writes: 731))
    assert_in_delta 0.006524, opus["cost_usd"], 1e-10
    assert_in_delta 0.003968, sonnet["cost_usd"], 1e-10
    assert_equal [2, 35, 727, 0], opus.values_at(*Giraffe::ModelUsage::TOKEN_FIELDS)
  end

  def test_reported_total_wins_even_at_zero
    [0.0, 0.8].each do |total|
      usage = call(success.merge("total_cost_usd" => total, "modelUsage" => {OPUS => {"costUSD" => 0.2}}))["usage"]
      assert_equal total, usage["cost_usd"]
    end
  end

  def test_each_model_can_report_or_estimate_its_share_in_a_mixed_call
    usage = bill("provider-id" => {"costUSD" => 0.25, "inputTokens" => 11}, SONNET => {"outputTokens" => 10_000, "inputTokens" => 9})
    assert_in_delta 0.350018, usage["cost_usd"], 1e-10
    assert_equal [20, 10_000], usage.values_at("input_tokens", "output_tokens")
    assert_equal 0.25, usage.dig("models", "provider-id", "cost_usd")
    assert_equal 9, usage.dig("models", SONNET, "input_tokens")
  end

  def test_aggregate_counters_are_not_added_to_the_breakdown
    doc = unbilled.merge("usage" => {"input_tokens" => 12, "output_tokens" => 4},
                         "modelUsage" => {SONNET => {"inputTokens" => 12, "outputTokens" => 4}})
    usage = call(doc)["usage"]
    assert_equal [12, 4], usage.values_at("input_tokens", "output_tokens")
    assert_in_delta 0.000064, usage["cost_usd"], 1e-10
  end

  def test_aggregate_only_uses_the_selected_model_and_distinct_cache_rates
    tokens = {"input_tokens" => 1, "cache_read_input_tokens" => 100, "cache_creation_input_tokens" => 30,
              "cache_creation" => {"ephemeral_5m_input_tokens" => 20, "ephemeral_1h_input_tokens" => 10}}
    usage = call(unbilled.merge("usage" => tokens), model: "opus")["usage"]
    assert_in_delta 0.000204, usage["cost_usd"], 1e-10
  end

  def test_bare_write_count_uses_five_minutes_and_canonical_model_supplies_the_price
    usage = bill("provider-alias" => {"cacheCreationInputTokens" => 1000, "canonicalModel" => SONNET})
    assert_in_delta 0.0025, usage.dig("models", "provider-alias", "cost_usd"), 1e-10
  end

  def test_a_single_named_model_can_use_aggregate_counters
    doc = unbilled.merge("usage" => {"input_tokens" => 15}, "modelUsage" => {OPUS => {}})
    assert_in_delta 0.000060, call(doc)["usage"]["cost_usd"], 1e-10
  end

  def test_a_partial_or_malformed_bill_never_settles_at_zero
    [{"inputTokens" => -1}, {"inputTokens" => "1"}, {"costUSD" => -0.1}, {"costUSD" => "0"}, {}, nil].each do |bad|
      assert_nil bill(SONNET => {"costUSD" => 0.3}, OPUS => bad)["cost_usd"]
    end
    assert_nil bill("unknown" => {"inputTokens" => 500})["cost_usd"]
  end

  def test_failure_reports_the_same_bill
    doc = unbilled.merge("subtype" => "error_max_turns", "modelUsage" => {OPUS => {"costUSD" => 0.075}})
    error = assert_raises(Giraffe::MaxTurns) { call(doc, model: "opus[max]") }
    assert_equal 0.075, error.usage["cost_usd"]
  end

  def test_missing_model_counters_do_not_release_the_reservation_for_unattributed_work
    rows = {SONNET => {"inputTokens" => 3}, OPUS => {"inputTokens" => 7}}
    doc = unbilled.merge("modelUsage" => rows, "usage" => {"input_tokens" => 10, "output_tokens" => 200})
    assert_nil call(doc)["usage"]["cost_usd"]
  end

  def test_mixed_models_cannot_price_unattributed_hour_writes_at_the_five_minute_rate
    rows = {SONNET => {"cacheCreationInputTokens" => 3}, OPUS => {"cacheCreationInputTokens" => 7}}
    usage = {"cache_creation" => {"ephemeral_1h_input_tokens" => 6, "ephemeral_5m_input_tokens" => 4}}
    assert_nil call(unbilled.merge("modelUsage" => rows, "usage" => usage))["usage"]["cost_usd"]
  end

  def test_priced_rows_must_still_account_for_all_work_without_a_result_total
    rows = {SONNET => {"inputTokens" => 3, "costUSD" => 0.03}, OPUS => {"inputTokens" => 7, "costUSD" => 0.02}}
    doc = unbilled.merge("modelUsage" => rows, "usage" => {"input_tokens" => 10, "output_tokens" => 30_000})
    assert_nil call(doc)["usage"]["cost_usd"]
    assert_nil call(doc.merge("modelUsage" => {SONNET => {"inputTokens" => 10, "costUSD" => 0.03}}))["usage"]["cost_usd"]
    assert_equal 0.6, call(doc.merge("total_cost_usd" => 0.6))["usage"]["cost_usd"]
  end

  def test_cache_lifetimes_are_not_needed_for_complete_reported_prices
    rows = {SONNET => {"cacheCreationInputTokens" => 3, "costUSD" => 0.03}, OPUS => {"cacheCreationInputTokens" => 7, "costUSD" => 0.02}}
    usage = {"cache_creation" => {"ephemeral_1h_input_tokens" => 10}}
    assert_in_delta 0.05, call(unbilled.merge("modelUsage" => rows, "usage" => usage))["usage"]["cost_usd"], 1e-10
  end

  def test_haiku_threshold_is_per_request_and_a_multi_turn_aggregate_cannot_establish_the_price
    doc = unbilled.merge("usage" => {"input_tokens" => 120_000})
    assert_nil call(doc, model: "haiku")["usage"]["cost_usd"]
    assert_nil bill("claude-haiku-5-5" => {"inputTokens" => 120_000})["cost_usd"]
    assert_in_delta 0.06, call(doc.merge("num_turns" => 1), model: "haiku")["usage"]["cost_usd"], 1e-10
    assert_equal 0.012, bill("haiku" => {"inputTokens" => 120_000, "costUSD" => 0.012})["cost_usd"]
  end

  private

  def unbilled = success.except("total_cost_usd")
  def bill(rows) = call(unbilled.merge("modelUsage" => rows)).fetch("usage")

  def counts(output:, writes:)
    {"inputTokens" => 2, "outputTokens" => output, "cacheReadInputTokens" => 0,
     "cacheCreationInputTokens" => writes, "cacheCreationEphemeral1hInputTokens" => writes, "cacheCreationEphemeral5mInputTokens" => 0}
  end
end
