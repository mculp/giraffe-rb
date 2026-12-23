# frozen_string_literal: true

require "json"
require "tmpdir"
require_relative "command"
require_relative "checks/excerpt"
require_relative "checks/sandi_status"
require_relative "checks/test_summary"
require_relative "checks/tool_outputs"
require_relative "ordered_pool"
require_relative "sandbox/cache_env"
require_relative "sandbox/ruby_paths"
require_relative "sandbox/seatbelt"
require_relative "sandbox/tool_env"

module Giraffe
  class Checks
    EXCERPT_LIMIT = Excerpt::LIMIT
    # The exit status of a check past its limits, after timeout(1): to its caller it simply failed.
    OVER_LIMIT = 124
    # How many commands run at once when a caller says they may.
    PARALLEL_LIMIT = 4

    def initialize(config, command: Command.new, sandbox: Sandbox::Seatbelt.new)
      @config, @command, @sandbox = config, command, sandbox
    end

    # The results are in the commands' order either way. `parallel` is for commands that only read the checkout.
    def run(cwd, commands: config["checks"], network: false, parallel: false)
      env = project_env(cwd)
      OrderedPool.map(commands, limit: parallel ? PARALLEL_LIMIT : 1) do |argv|
        status, output = capture(argv: confined(argv, cwd: cwd, network: network), cwd: cwd, env: Sandbox::ToolEnv.for_command(argv, env: env))
        check_result(argv: argv, status: status, output: output)
      end
    end

    # Runs a registered tool's argv (never supplied by a panel or model) and returns its structured outputs.
    # "status" is "ok" for a clean run, "failed" for a nonzero exit, "limit" for a timeout or oversized output, and
    # "invalid" for stdout that is not a JSON object naming exactly the declared outputs. Only "ok" is a pass.
    def run_tool(cwd, tool:)
      with_warnings(tool: tool, result: ToolOutputs.result(capture_tool(cwd, tool: tool), declared: tool.fetch("outputs")))
    rescue CommandLimit => error
      with_warnings(tool: tool, result: ToolOutputs.build(status: "limit", exit_code: OVER_LIMIT, outputs: {}, excerpt: error.message))
    rescue Errno::ENOENT, Errno::EACCES, Errno::ENOEXEC, Errno::E2BIG => error
      with_warnings(tool: tool, result: ToolOutputs.build(status: "failed", exit_code: 127, outputs: {}, excerpt: error.message))
    end

    private

    attr_reader :config, :command, :sandbox

    def check_result(argv:, status:, output:)
      row = {"command" => argv, "label" => check_label(argv), "exit_code" => status, "excerpt" => Excerpt.new(output, exit_code: status).to_s}
      row.merge!(test_evidence(output))
      row["sandbox"] = false if unsandboxed?(argv)
      sandi = SandiStatus.command?(argv) && SandiStatus.read(output.scrub, exit_code: status)
      sandi ? row.merge("sandi" => sandi) : row
    end

    def test_evidence(output)
      summary = TestSummary.read(output)
      summary.empty? ? {} : {"test_summary" => summary}
    end

    def check_label(argv)
      return "Sandi ratchet" if SandiStatus.command?(argv)
      Array(argv).first(3).filter_map { |part| safe_token(part.to_s) }.join(" ")
    end

    def safe_token(token)
      clean = token.include?("/") || token.include?("\\") ? File.basename(token) : token
      clean unless clean.empty?
    end

    # With sandbox_checks off, a declared network: false or writes: false is not enforced by the OS. Say so on the
    # evidence instead of implying it was confined.
    def with_warnings(tool:, result:)
      warnings = config["sandbox_checks"] ? [] : ToolOutputs.unenforced_warnings(tool.fetch("capabilities"))
      warnings.empty? ? result : result.merge("warnings" => warnings)
    end

    def capture_tool(cwd, tool:)
      limits = tool.fetch("limits")
      env = Sandbox::ToolEnv.for_command(tool.fetch("argv"), env: project_env(cwd))
      command.capture(tool_argv(cwd, tool: tool), cwd: cwd, env: env, clean_env: true,
                      timeout: limits.fetch("timeout_seconds"), limit: limits.fetch("max_output_bytes"))
    end

    def project_env(cwd)
      overrides = config.fetch("check_env", {})
      base = ENV.slice(*Command::PROJECT_ENV).merge(Sandbox::CacheEnv.new.defaults).merge(overrides).merge("CI" => "1")
      Sandbox::ToolEnv.apply(Sandbox::RubyPaths.new(cwd: cwd, env: ENV).env_with_target_path(base))
    end

    def tool_argv(cwd, tool:)
      caps = tool.fetch("capabilities")
      return tool.fetch("argv") unless config["sandbox_checks"]
      sandbox.wrap(tool.fetch("argv"), cwd: cwd, network: caps["network"] == true, writes: caps["writes"] == true)
    end

    def capture(argv:, cwd:, env:)
      result = command.capture(argv, cwd: cwd, env: env, clean_env: true, timeout: config["check_timeout"])
      [result["status"], result["stdout"] + result["stderr"]]
    rescue CommandLimit => error
      [OVER_LIMIT, error.message]
    end

    # Unsandboxed only when the configuration says so, never because the host has no sandbox: it refuses instead.
    def confined(argv, cwd:, network:)
      return argv if !config["sandbox_checks"] || unsandboxed?(argv)
      sandbox.wrap(argv, cwd: cwd, network: network)
    end

    def unsandboxed?(argv) = config["unsandboxed_checks"].to_a.include?(argv)
  end
end
