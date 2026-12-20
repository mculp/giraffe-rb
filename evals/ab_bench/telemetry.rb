# frozen_string_literal: true

module GiraffeAbBench
  # Immutable result of one model CLI invocation.
  CallMetric = Data.define(:text, :model_calls, :input_tokens, :output_tokens, :estimated_cost_usd, :model_ids, :error) do
    def self.empty(error: nil)
      new(text: "", model_calls: 0, input_tokens: 0, output_tokens: 0, estimated_cost_usd: 0.0, model_ids: [], error: error)
    end
  end

  # Accumulates model telemetry across multiple calls within one (task, arm) trial and emits JSONL rows.
  class Telemetry
    def initialize(calls: [])
      @calls = calls.dup
    end

    def record(metric)
      calls << metric
      metric
    end

    def summary
      {"model_calls" => calls.sum(&:model_calls), "input_tokens" => calls.sum(&:input_tokens),
       "output_tokens" => calls.sum(&:output_tokens), "estimated_cost_usd" => calls.sum(&:estimated_cost_usd).round(6),
       "model_ids" => calls.flat_map(&:model_ids).uniq}
    end

    def first_error = calls.map(&:error).compact.first

    def build_row(meta:, grade:, diff_lines:, wall_seconds:)
      meta.merge(
        "passed" => grade.passed, "tests_run" => grade.tests_run, "assertions" => grade.assertions,
        "failures" => grade.failures, "wall_seconds" => wall_seconds.round(3),
        "diff_lines" => diff_lines, "error" => first_error
      ).merge(summary)
    end

    private

    attr_reader :calls
  end
end
