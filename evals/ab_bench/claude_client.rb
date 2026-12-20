# frozen_string_literal: true

require "json"
require_relative "command_exec"
require_relative "telemetry"

module GiraffeAbBench
  # Invokes `claude -p --output-format json` with Giraffe's isolation flags and parses token/cost telemetry.
  class ClaudeClient
    ISOLATION = [
      "--setting-sources", "", "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}',
      "--permission-mode", "dontAsk", "--disable-slash-commands", "--no-session-persistence"
    ].freeze
    READ_TOOLS = %w[Read Grep Glob].freeze
    WRITE_TOOLS = %w[Read Grep Glob Edit Write Bash].freeze
    DENIED_PATHS = [
      "--disallowedTools", "Agent", "Task", "WebFetch", "WebSearch", "mcp__*",
      "Edit(/**/.git/**)", "Edit(/.git)", "Edit(/**/.env*)"
    ].freeze

    def initialize(model: "sonnet", exec: CommandExec.new, bin: "claude")
      @model, @exec, @bin = model, exec, bin
    end

    def run(prompt:, cwd:, writable: false, limits: {})
      argv = build_argv(writable: writable, max_turns: limits.fetch(:max_turns, 18))
      res = exec.capture(argv, cwd: cwd, env: call_env, options: {input: prompt, timeout: limits.fetch(:timeout, 120)})
      parse_response(res)
    end

    private

    attr_reader :model, :exec, :bin

    def build_argv(writable:, max_turns:)
      tools = writable ? WRITE_TOOLS : READ_TOOLS
      allowed = writable ? [*READ_TOOLS, "Edit(/**)", "Write(/**)", "Bash(ruby:*)", "Bash(git diff:*)", "Bash(git status:*)"] : READ_TOOLS
      [bin, "-p", "--output-format", "json", *ISOLATION, "--tools", tools.join(","),
       "--allowedTools", *allowed, *denied_for(writable), "--max-turns", max_turns.to_s, "--model", model]
    end

    def denied_for(writable)
      writable ? DENIED_PATHS : [*DENIED_PATHS, "Bash", "Edit", "Write"]
    end

    def call_env
      {"CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC" => "1", "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_TERMINAL_PROMPT" => "0"}
    end

    def parse_response(res)
      doc = extract_result_event(res.stdout)
      return error_metric(res: res, doc: doc) if res.timed_out || doc.nil? || doc["is_error"]
      build_metric(doc, error: res.status.zero? ? nil : "exit=#{res.status}")
    end

    def extract_result_event(stdout)
      parsed = JSON.parse(stdout)
      return parsed if parsed.is_a?(Hash)
      parsed.reverse.find { |ev| ev.is_a?(Hash) && ev["type"] == "result" } if parsed.is_a?(Array)
    rescue JSON::ParserError
      parse_ndjson_result(stdout)
    end

    def parse_ndjson_result(stdout)
      events = stdout.to_s.lines.filter_map { |line| parse_line(line) }
      events.reverse.find { |ev| ev.is_a?(Hash) && ev["type"] == "result" }
    end

    def parse_line(line)
      text = line.strip
      text.empty? ? nil : JSON.parse(text)
    rescue JSON::ParserError
      nil
    end

    def build_metric(doc, error:)
      usage = doc["usage"].is_a?(Hash) ? doc["usage"] : {}
      CallMetric.new(text: doc["result"].to_s, model_calls: 1, input_tokens: total_input_tokens(usage),
                     output_tokens: usage["output_tokens"].to_i, estimated_cost_usd: doc["total_cost_usd"].to_f,
                     model_ids: resolve_models(doc), error: error)
    end

    def total_input_tokens(usage)
      usage["input_tokens"].to_i + usage["cache_creation_input_tokens"].to_i + usage["cache_read_input_tokens"].to_i
    end

    def resolve_models(doc)
      usage = doc["modelUsage"]
      return usage.keys.sort if usage.is_a?(Hash) && !usage.empty?
      [model]
    end

    def error_metric(res:, doc:)
      reason = res.timed_out ? "timeout" : (doc&.dig("result") || res.stderr.lines.first || "claude_error").to_s.strip
      return build_metric(doc, error: reason[0, 200]) if doc.is_a?(Hash)
      CallMetric.new(text: "", model_calls: 1, input_tokens: 0, output_tokens: 0, estimated_cost_usd: 0.0,
                     model_ids: [model], error: reason[0, 200])
    end
  end
end
