# frozen_string_literal: true

require "json"
require_relative "../../pr_graph/claude_model"
require_relative "tool_profile"

module Giraffe
  module Runners
    # The claude command line for one task. A call is given only the tools it needs, and edits only when its task says
    # it may.
    class ClaudeArgv
      # The API refuses a oneOf at the top of a tool's schema, and every role's schema is one. So the shape travels
      # one level down and comes back the same way; Model still validates what is inside.
      ENVELOPE = "output"
      # The most turns any one call may be given, however many were granted.
      MAX_TURNS = 200
      # No shell, remote connector, subagent or publishing tools in any model call, unless its task's profile names
      # them. A profile can open the shell, by prefix, inside the sandbox, or unsandboxed (build_sandbox="off"), and
      # subagents, and nothing else on DENIED.
      READING = %w[Read Grep Glob].freeze
      WRITING = %w[Edit Write].freeze
      # Neither the engineer's settings nor any connector reaches a call. A sandboxed profile's settings come with
      # --settings, which Claude Code loads whatever the setting sources.
      ISOLATION = ["--setting-sources", "", "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}'].freeze
      # Both refuse whatever --allowedTools does not name, since a -p call has nobody to ask. A call with a shell runs
      # under CLAUDE_CODE_SUBPROCESS_ENV_SCRUB, where Claude Code allows only "default": asked for "dontAsk" it changes
      # the mode itself and warns on stderr, which then passes for the reason of any call that fails.
      PERMISSION_MODE = "dontAsk"
      SCRUBBED_PERMISSION_MODE = "default"
      # What no call may use, and the paths a writer may not edit.
      DENIED = ["--disallowedTools", "Bash", "Agent", "Task", "WebFetch", "WebSearch", "mcp__*",
                "Edit(/**/.git/**)", "Edit(/.git)", "Edit(/**/.claude/**)", "Edit(/**/.cursor/**)",
                "Edit(/**/.env*)", "Edit(/**/AGENTS.md)", "Edit(/**/CLAUDE.md)"].freeze
      # A call runs no slash command and leaves no session behind.
      STATELESS = ["--disable-slash-commands", "--no-session-persistence"].freeze
      # The existing string catalog can pin a level, e.g. opus[high] or claude-sonnet-5-6[1m][max].
      SELECTION = /\A([a-z0-9][a-z0-9_.:@\/-]*(?:\[(?:1m|200k)\])?)(?:\[([a-z]+)\])?\z/i

      def initialize(config:, task:)
        @config, @task = config, task
        selected = task.model || configured_models.fetch(task.step, config["model"])
        @model, level = parse(selected)
        @effort = profile.effort || level
        validate_effort! if effort
      end

      attr_reader :model, :effort

      def to_a
        [config["claude_bin"], "-p", "--output-format", "json", "--json-schema", JSON.generate(enveloped), *ISOLATION, "--permission-mode", permission_mode,
         "--tools", tools.join(","), "--allowedTools", *allowed, *denied, *sandbox, *STATELESS,
         "--max-turns", max_turns.to_s, "--max-budget-usd", task.budget_usd.to_s, "--model", model, *effort_flag]
      end

      private

      attr_reader :config, :task

      def parse(selected)
        match = selected.is_a?(String) && SELECTION.match(selected)
        raise Error, "expected a Claude model name with optional [effort]" unless match
        match.captures
      end

      def validate_effort!
        raise Error, "effort must be one of #{ToolProfile::EFFORTS.join(', ')}" unless ToolProfile::EFFORTS.include?(effort)
        raise Error, "#{model} does not support #{effort} effort" unless PrGraph::ClaudeModel.new(model).supports_effort?(effort)
      end

      def enveloped = {"type" => "object", "properties" => {ENVELOPE => task.schema}, "required" => [ENVELOPE], "additionalProperties" => false}
      def tools = (task.writable ? READING + WRITING : READING) + opened
      def allowed = (task.writable ? [*READING, "Edit(/**)"] : READING) + profile.bash_rules + (profile.subagents? ? ["Agent"] : [])
      # A deny outranks any allow, so what the profile opens leaves the deny list. Every other entry stays.
      def denied = DENIED - opened - (profile.subagents? ? ["Task"] : [])
      def opened = [*("Bash" if profile.shell?), *("Agent" if profile.subagents?)]
      def sandbox = profile.sandboxed? ? ["--settings", JSON.generate({"sandbox" => profile.sandbox})] : []
      def effort_flag = effort ? ["--effort", effort] : []
      def permission_mode = profile.shell? ? SCRUBBED_PERMISSION_MODE : PERMISSION_MODE
      def profile = task.profile
      # The task's turn limit wins over the pinned config, which is never changed; no call exceeds the cap.
      def max_turns = [Integer(task.max_turns || config["max_turns"]), MAX_TURNS].min
      def configured_models = config["models"].is_a?(Hash) ? config["models"] : {}
    end
  end
end
