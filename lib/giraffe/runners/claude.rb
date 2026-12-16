# frozen_string_literal: true

require "json"
require "rubygems/version"
require_relative "../command"
require_relative "../model_usage"
require_relative "claude_argv"

module Giraffe
  module Runners
    class Claude
      MIN_VERSION = Gem::Version.new("2.1.312")
      # Where the answer comes back: ClaudeArgv sends the schema one level down under this name.
      ENVELOPE = ClaudeArgv::ENVELOPE
      # The sandbox cannot keep a command from the keychain, where a system git configuration's credential helper finds
      # a GitHub login. So git is given no credential helper, and never prompts for one.
      NO_GIT_CREDENTIALS = {"GIT_TERMINAL_PROMPT" => "0", "GIT_CONFIG_COUNT" => "1", "GIT_CONFIG_KEY_0" => "credential.helper", "GIT_CONFIG_VALUE_0" => ""}.freeze
      def initialize(config, command: Command.new)
        @config, @command = config, command
        @checked = false
      end

      def call(task)
        check_version!(task.cwd) unless checked
        read(step: task.step, result: capture(task))
      rescue JSON::ParserError
        raise InvalidOutput, "Claude returned malformed JSON"
      end

      private

      attr_reader :config, :command, :checked

      # Input travels over stdin, never in process arguments.
      def capture(task)
        command.capture(ClaudeArgv.new(config: config, task: task).to_a, cwd: task.cwd, env: environment(task.profile), clean_env: true,
                        input: task.prompt, timeout: config["call_timeout"])
      end

      # Only model authentication is inherited. A call that may run commands has them run with that authentication
      # scrubbed, so project code never holds it, and gets what project code may inherit, such as where gems go;
      # its subagents run on the profile's model.
      def environment(profile)
        env = ENV.slice(*inherited(profile), "ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN").merge("CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC" => "1")
        env["CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"] = "1" if profile.shell?
        env.merge!(NO_GIT_CREDENTIALS) if profile.sandboxed?
        env["CLAUDE_CODE_SUBAGENT_MODEL"] = profile.subagents if profile.subagents?
        env
      end

      def inherited(profile) = profile.shell? ? Command::PROJECT_ENV : Command::BASE_ENV

      # What claude printed: its answer and what it cost, or why it is not an answer.
      def read(step:, result:)
        doc = result_event(JSON.parse(result["stdout"]))
        usage = reported_usage(doc)
        return {"output" => doc["structured_output"][ENVELOPE], "usage" => usage} if succeeded?(result: result, doc: doc)
        raise failure(step: step, result: result, doc: doc).tap { |error| error.usage = usage }
      end

      # With verbose on, which ~/.claude.json can set past --setting-sources, claude prints every event as one array.
      def result_event(parsed)
        return parsed unless parsed.is_a?(Array)
        # No result event reports no cost, so the call's reservation stays, as it does for malformed JSON.
        parsed.reverse.find { |event| event.is_a?(Hash) && event["type"] == "result" } || raise(InvalidOutput, "Claude returned no result")
      end

      def succeeded?(result:, doc:)
        result["status"].zero? && doc["type"] == "result" && doc["subtype"] == "success" && !doc["is_error"] &&
          doc["structured_output"].is_a?(Hash) && doc["structured_output"].key?(ENVELOPE)
      end

      def reported_usage(doc)
        billing = {"cost_usd" => doc.fetch("total_cost_usd", 0.0), "turns" => doc.fetch("num_turns", 0)}
        billing.merge(ModelUsage.tokens(doc["usage"]))
      end

      def failure(step:, result:, doc:)
        reason = failure_reason(result: result, doc: doc)
        kind = doc["subtype"] == "error_max_turns" ? MaxTurns : Error
        kind.new("Claude #{step} did not return a successful structured result: #{Command.tail(reason.to_s)}")
      end

      def failure_reason(result:, doc:) = [doc["result"], doc["subtype"], result["status"]].compact.first

      def check_version!(cwd)
        version = command.run!([config["claude_bin"], "--version"], cwd: cwd, timeout: 15)[/\d+\.\d+\.\d+/]
        raise Error, "Claude Code #{MIN_VERSION} or newer is required" unless version && Gem::Version.new(version) >= MIN_VERSION
        @checked = true
      end
    end
  end
end
