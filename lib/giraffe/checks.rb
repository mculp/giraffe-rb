# frozen_string_literal: true

require_relative "command"
require_relative "checks/excerpt"
require_relative "sandbox/seatbelt"

module Giraffe
  class Checks
    EXCERPT_LIMIT = Excerpt::LIMIT
    # The exit status of a check past its limits, after timeout(1): to its caller it simply failed.
    OVER_LIMIT = 124

    def initialize(config, command: Command.new, sandbox: Sandbox::Seatbelt.new)
      @config, @command, @sandbox = config, command, sandbox
    end

    def run(cwd, commands = @config["checks"], network: false)
      env = ENV.slice(*Command::PROJECT_ENV).merge("CI" => "1")
      commands.map do |argv|
        status, output = capture(confined(argv, cwd, network), cwd, env)
        {"command" => argv, "exit_code" => status, "excerpt" => Excerpt.new(output, exit_code: status).to_s}
      end
    end

    private

    def capture(argv, cwd, env)
      result = @command.capture(argv, cwd: cwd, env: env, clean_env: true, timeout: @config["check_timeout"])
      [result["status"], result["stdout"] + result["stderr"]]
    rescue CommandLimit => error
      [OVER_LIMIT, error.message]
    end

    # Unsandboxed only when the configuration says so, never because the host has no sandbox: it refuses instead.
    def confined(argv, cwd, network) = @config["sandbox_checks"] ? @sandbox.wrap(argv, cwd: cwd, network: network) : argv
  end
end
