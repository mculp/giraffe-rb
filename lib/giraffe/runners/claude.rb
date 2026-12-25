# frozen_string_literal: true

require "json"
require "rubygems/version"
require_relative "../command"
require_relative "../sandbox/cache_env"
require_relative "../sandbox/ruby_paths"
require_relative "claude_argv"
require_relative "claude_failure"
require_relative "claude_usage"

module Giraffe
  module Runners
    class Claude
      MIN_VERSION = Gem::Version.new("2.1.312")
      # Where the answer comes back: ClaudeArgv sends the schema one level down under this name.
      ENVELOPE = ClaudeArgv::ENVELOPE
      # On a subscription, Claude Code keeps a -p run's prompt cache for an hour, and writing to it costs 2 times the input
      # price instead of 1.25. A call's turns follow each other within minutes and no later call continues it, so five
      # minutes are enough.
      CALL_ENV = {"CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC" => "1", "CLAUDE_CODE_PROMPT_CACHE_TTL" => "5m"}.freeze
      # The sandbox cannot keep a command from the keychain, where a system git configuration's credential helper finds
      # a GitHub login. So git is given no credential helper, and never prompts for one.
      NO_GIT_CREDENTIALS = {"GIT_TERMINAL_PROMPT" => "0", "GIT_CONFIG_COUNT" => "1", "GIT_CONFIG_KEY_0" => "credential.helper", "GIT_CONFIG_VALUE_0" => ""}.freeze
      # A sandboxed shell cannot read a global hooks directory under the hidden home, so git is given none, after the credential helper.
      NO_GIT_HOOKS = {"GIT_CONFIG_KEY_1" => "core.hooksPath", "GIT_CONFIG_VALUE_1" => "/dev/null"}.freeze
      # Safe project/toolchain/proxy variables a shell call may inherit; never controller, GitHub, Linear, or Temper credentials.
      SHELL_ENV = [*Command::PROJECT_ENV,
                   "RBENV_ROOT", "RBENV_VERSION", "ASDF_DIR", "ASDF_DATA_DIR",
                   "MISE_DATA_DIR", "MISE_CACHE_DIR", "MISE_CONFIG_DIR", "MISE_STATE_DIR",
                   "BUNDLE_APP_CONFIG", "BUNDLE_USER_HOME", "BUNDLE_USER_CACHE", "BUNDLE_USER_CONFIG", "BUNDLE_USER_PLUGIN",
                   "BUNDLE_GEMFILE", "RUBYGEMS_HOST",
                   "NPM_CONFIG_CACHE", "npm_config_cache", "PNPM_HOME", "PNPM_STORE_DIR", "YARN_CACHE_FOLDER", "COREPACK_HOME",
                   "NVM_DIR", "NODENV_ROOT", "VOLTA_HOME",
                   "XDG_CACHE_HOME", "XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_STATE_HOME",
                   "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "no_proxy",
                   "SSL_CERT_FILE", "SSL_CERT_DIR", "NODE_EXTRA_CA_CERTS"].freeze

      def initialize(config, command: Command.new)
        @config, @command = config, command
        @checked = false
      end

      # Each call is a process of its own, so two can run at once.
      def concurrent? = true

      def call(task)
        argv = ClaudeArgv.new(config: config, task: task)
        result = capture(task, argv: argv.to_a)
        read(task, result: result, argv: argv)
      rescue JSON::ParserError
        raise ClaudeFailure.malformed(step: task.step, result: result, profile: task.profile)
      end

      # The model a call for this task runs on, recorded when the call is dispatched.
      def model_for(task) = selection_for(task).fetch(:model)

      def selection_for(task)
        argv = ClaudeArgv.new(config: config, task: task)
        {model: argv.model, effort: argv.effort}
      end

      private

      attr_reader :config, :command, :checked

      # Input travels over stdin, never in process arguments.
      def capture(task, argv:)
        check_version!(task.cwd) unless checked
        command.capture(argv, cwd: task.cwd, env: environment(task.profile, cwd: task.cwd), clean_env: true,
                        input: task.prompt, timeout: config["call_timeout"])
      end

      # Only model authentication is inherited. A call that may run commands has them run with that authentication
      # scrubbed, so project code never holds it, and gets safe toolchain/proxy variables; its subagents run on the profile's model.
      def environment(profile, cwd:)
        env = ENV.slice(*inherited(profile), "ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN").merge(CALL_ENV)
        apply_shell_env!(env, profile: profile, cwd: cwd) if profile.shell?
        env["CLAUDE_CODE_SUBAGENT_MODEL"] = profile.subagents if profile.subagents?
        env
      end

      def apply_shell_env!(env, profile:, cwd:)
        env["CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"] = "1"
        env.merge!(NO_GIT_CREDENTIALS) if profile.unrestricted_shell?
        apply_sandbox_env!(env) if profile.sandboxed?
        env.replace(Sandbox::RubyPaths.new(cwd: cwd, env: ENV).env_with_target_path(env))
      end

      # Hooks are disabled and user caches move to a writable temporary directory, replacing inherited home-folder values.
      def apply_sandbox_env!(env)
        env.merge!(NO_GIT_HOOKS, "GIT_CONFIG_COUNT" => "2")
        env.merge!(Sandbox::CacheEnv.new.defaults)
      end

      def inherited(profile) = profile.shell? ? SHELL_ENV : Command::BASE_ENV

      # What claude printed: its answer and what it cost, or why it is not an answer.
      def read(task, result:, argv:)
        doc = result_event(parse_stdout(result["stdout"]))
        usage = ClaudeUsage.new(doc, model: argv.model).to_h
        return {"output" => doc["structured_output"][ENVELOPE], "usage" => usage} if succeeded?(result: result, doc: doc)
        raise ClaudeFailure.for_result(step: task.step, result: result, doc: doc, profile: task.profile).tap { |error| error.usage = usage }
      end

      def parse_stdout(raw)
        JSON.parse(raw)
      rescue JSON::ParserError
        parse_ndjson(raw) || raise
      end

      def parse_ndjson(raw)
        lines = raw.to_s.lines.map(&:strip).reject(&:empty?)
        events = lines.size > 1 ? lines.map { |line| JSON.parse(line) } : nil
        events if events&.all?(Hash)
      rescue JSON::ParserError
        nil
      end

      # With verbose on, which ~/.claude.json can set past --setting-sources, claude prints every event as one array.
      def result_event(parsed)
        return parsed if parsed.is_a?(Hash)
        raise InvalidOutput, "Claude returned malformed JSON" unless parsed.is_a?(Array)
        # No result event reports no cost, so the call's reservation stays, as it does for malformed JSON.
        parsed.reverse.find { |event| event.is_a?(Hash) && event["type"] == "result" } || raise(InvalidOutput, "Claude returned no result")
      end

      def succeeded?(result:, doc:)
        result["status"].zero? && doc["type"] == "result" && doc["subtype"] == "success" && !doc["is_error"] &&
          doc["structured_output"].is_a?(Hash) && doc["structured_output"].key?(ENVELOPE)
      end

      def check_version!(cwd)
        version = command.run!([config["claude_bin"], "--version"], cwd: cwd, timeout: 15)[/\d+\.\d+\.\d+/]
        raise Error, "Claude Code #{MIN_VERSION} or newer is required" unless version && Gem::Version.new(version) >= MIN_VERSION
        @checked = true
      end
    end
  end
end
