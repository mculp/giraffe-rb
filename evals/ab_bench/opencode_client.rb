# frozen_string_literal: true

require "json"
require_relative "command_exec"
require_relative "telemetry"

module GiraffeAbBench
  # Invokes `opencode run --archived --agent plan --format json` for fast, low-cost/free codebase research.
  class OpencodeClient
    def initialize(model: "opencode/deepseek-v4.1-flash-free", exec: CommandExec.new, bin: "opencode")
      @model, @exec, @bin = model, exec, bin
    end

    def run(prompt:, cwd:, writable: false, limits: {})
      _ = writable
      argv = [bin, "run", "--archived", "--agent", "plan", "-m", model, "--format", "json", prompt]
      res = exec.capture(argv, cwd: cwd, env: {"GIT_CONFIG_GLOBAL" => "/dev/null"}, options: {timeout: limits.fetch(:timeout, 90)})
      parse_events(res)
    end

    private

    attr_reader :model, :exec, :bin

    def parse_events(res)
      events = res.stdout.to_s.lines.filter_map { |line| parse_json_line(line) }
      text = events.select { |ev| ev["type"] == "text" }.map { |ev| ev.dig("part", "text").to_s }.join("\n").strip
      err_ev = events.find { |ev| ev["type"] == "error" }&.dig("error", "message")
      build_metric(text: text, finishes: events.select { |ev| ev["type"] == "step_finish" }, res: res, err_ev: err_ev)
    end

    def build_metric(text:, finishes:, res:, err_ev:)
      in_tok, out_tok, cost = sum_finishes(finishes)
      err = error_for(res: res, text: text, err_ev: err_ev)
      CallMetric.new(text: text, model_calls: 1, input_tokens: in_tok, output_tokens: out_tok,
                     estimated_cost_usd: cost, model_ids: [model], error: err)
    end

    def sum_finishes(finishes)
      in_tok = finishes.sum { |ev| finish_input_tokens(ev.dig("part", "tokens") || {}) }
      out_tok = finishes.sum { |ev| finish_output_tokens(ev.dig("part", "tokens") || {}) }
      cost = finishes.sum { |ev| ev.dig("part", "cost").to_f }
      [in_tok, out_tok, cost]
    end

    def finish_input_tokens(tokens)
      cache = tokens["cache"].is_a?(Hash) ? tokens["cache"] : {}
      tokens["input"].to_i + cache["read"].to_i + cache["write"].to_i
    end

    def finish_output_tokens(tokens)
      tokens["output"].to_i + tokens["reasoning"].to_i
    end

    def error_for(res:, text:, err_ev:)
      return "timeout" if res.timed_out
      return err_ev.to_s[0, 200] unless err_ev.nil? || err_ev.empty?
      return "exit=#{res.status}: #{res.stderr.lines.first.to_s.strip}"[0, 200] unless res.status.zero?
      text.empty? ? "empty_research_response" : nil
    end

    def parse_json_line(line)
      raw = line.strip
      raw.empty? ? nil : JSON.parse(raw)
    rescue JSON::ParserError
      nil
    end
  end
end
