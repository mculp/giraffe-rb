# frozen_string_literal: true

require "json"
require_relative "../../pr_graph/claude_model"
require_relative "../command"
require_relative "../errors"
require_relative "../runners/claude"
require_relative "../runners/claude_argv"
require_relative "../runners/tool_profile"
require_relative "../sandbox/cache_env"
require_relative "../sandbox/claude_shell"
require_relative "../sandbox/ruby_paths"

module Giraffe
  module Eval
    # Command line, sandbox settings, and scrubbed environment for a plain single-agent Claude or Codex trial.
    class VanillaArgv
      RUNNERS = %w[claude codex].freeze
      CLAUDE_TOOLS = "Read,Grep,Glob,Edit,Write,Bash"
      CLAUDE_ALLOWED = ["Read", "Grep", "Glob", "Edit(/**)", "Write(/**)", "Bash"].freeze
      CLAUDE_ISOLATION = ["--setting-sources", "", "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}',
                          "--permission-mode", Runners::ClaudeArgv::SCRUBBED_PERMISSION_MODE, "--tools", CLAUDE_TOOLS, "--allowedTools", *CLAUDE_ALLOWED,
                          "--disable-slash-commands", "--no-session-persistence"].freeze
      SAFE_ENV = (Runners::Claude::SHELL_ENV - %w[CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY OPENAI_API_KEY OPENROUTER_API_KEY]).freeze
      CODEX_ENV = %w[OPENAI_API_KEY CODEX_HOME].freeze
      CLAUDE_ENV = %w[ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN].freeze
      FAIL_CLOSED_SANDBOX = {"enabled" => true, "failIfUnavailable" => true, "allowUnsandboxedCommands" => false}.freeze

      def initialize(settings, prompt:, budget_usd:, cwd:)
        @settings, @prompt, @budget_usd, @cwd = settings, prompt, budget_usd, cwd
      end

      attr_reader :budget_usd

      def runner = settings["runner"].to_s
      def model = settings["model"].to_s
      def effort = settings["effort"]&.to_s

      def validate!(enforce_budget: false)
        check_runner!
        check_model!
        check_effort! if effort
        check_codex_budget! if enforce_budget && runner == "codex"
        self
      end

      def to_a
        validate!
        runner == "claude" ? claude_argv : codex_argv
      end

      def env
        validate!
        runner == "claude" ? claude_env : base_env(CODEX_ENV)
      end

      def input = prompt

      private

      attr_reader :settings, :prompt, :cwd

      def base_env(auth_keys)
        ENV.slice(*SAFE_ENV, *auth_keys).merge(Runners::Claude::NO_GIT_CREDENTIALS, Runners::Claude::NO_GIT_HOOKS,
                                               "GIT_CONFIG_COUNT" => "2", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC" => "1")
      end

      def claude_env
        scrubbed = base_env(CLAUDE_ENV).merge("CLAUDE_CODE_SUBPROCESS_ENV_SCRUB" => "1").merge(Sandbox::CacheEnv.new.defaults)
        Sandbox::RubyPaths.new(cwd: cwd, env: ENV).env_with_target_path(scrubbed)
      end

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

      def check_codex_budget!
        return if settings["allow_uncapped_budget"] == true
        raise Error, "vanilla codex arm cannot enforce a spending cap (codex exec has no budget flag); set allow_uncapped_budget: true to opt in"
      end

      def claude_argv
        bin = settings.fetch("claude_bin", "claude")
        [bin, "-p", "--output-format", "stream-json", "--verbose", "--model", model, *claude_effort,
         "--max-budget-usd", budget_usd.to_s, "--settings", JSON.generate({"sandbox" => claude_sandbox}), *CLAUDE_ISOLATION]
      end

      def claude_sandbox
        return FAIL_CLOSED_SANDBOX unless File.directory?(cwd)
        shell = {"build_sandbox" => "standard", "shell_domains" => []}.merge(settings.slice("shell_writes"))
        Sandbox::ClaudeShell.new(shell, env: ENV).profile(cwd).sandbox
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
