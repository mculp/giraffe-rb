# frozen_string_literal: true

require_relative "../../pr_graph/claude_model"
require_relative "../command"
require_relative "../errors"
require_relative "../runners/claude"
require_relative "../runners/tool_profile"

module Giraffe
  module Eval
    # Command line and scrubbed environment for a plain single-agent Claude or Codex trial.
    class VanillaArgv
      RUNNERS = %w[claude codex].freeze
      CLAUDE_ISOLATION = ["--setting-sources", "", "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}',
                          "--permission-mode", "bypassPermissions", "--disable-slash-commands", "--no-session-persistence"].freeze
      SAFE_ENV = (Runners::Claude::SHELL_ENV - %w[CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY OPENAI_API_KEY OPENROUTER_API_KEY]).freeze
      CODEX_ENV = %w[OPENAI_API_KEY CODEX_HOME].freeze
      CLAUDE_ENV = %w[ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN].freeze

      def initialize(settings, prompt:, budget_usd:, cwd:)
        @settings, @prompt, @budget_usd, @cwd = settings, prompt, budget_usd, cwd
      end

      attr_reader :budget_usd

      def runner = settings["runner"].to_s
      def model = settings["model"].to_s
      def effort = settings["effort"]&.to_s

      def validate!
        check_runner!
        check_model!
        check_effort! if effort
        self
      end

      def to_a
        validate!
        runner == "claude" ? claude_argv : codex_argv
      end

      def env
        validate!
        base = ENV.slice(*SAFE_ENV, *(runner == "claude" ? CLAUDE_ENV : CODEX_ENV))
        base.merge(Runners::Claude::NO_GIT_CREDENTIALS, Runners::Claude::NO_GIT_HOOKS, "GIT_CONFIG_COUNT" => "2",
                   "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC" => "1")
      end

      def input = prompt

      private

      attr_reader :settings, :prompt, :cwd

      def check_runner!
        raise Error, "vanilla arm runner must be one of #{RUNNERS.join(', ')}" unless RUNNERS.include?(runner)
      end

      def check_model!
        raise Error, "vanilla arm requires a model name" if model.strip.empty?
      end

      def check_effort!
        allowed = Runners::ToolProfile::EFFORTS
        raise Error, "vanilla arm effort must be one of #{allowed.join(', ')}" unless allowed.include?(effort)
        return unless runner == "claude"
        raise Error, "#{model} does not support #{effort} effort" unless PrGraph::ClaudeModel.new(model).supports_effort?(effort)
      end

      def claude_argv
        bin = settings.fetch("claude_bin", "claude")
        [bin, "-p", "--output-format", "stream-json", "--verbose", "--model", model, *claude_effort,
         "--max-budget-usd", budget_usd.to_s, *CLAUDE_ISOLATION]
      end

      def codex_argv
        bin = settings.fetch("codex_bin", "codex")
        [bin, "exec", "--json", "--ephemeral", "--skip-git-repo-check", "--sandbox", "workspace-write",
         "--model", model, *codex_effort, "-C", cwd, "-"]
      end

      def claude_effort = effort ? ["--effort", effort] : []
      def codex_effort = effort ? ["-c", "model_reasoning_effort=#{effort}"] : []
    end
  end
end
