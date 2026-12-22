# frozen_string_literal: true

require_relative "check"
require_relative "../sandbox/tool_env"

module Giraffe
  class Doctor
    # Verifies required host binaries (git, runner, gh) and configured check command executables.
    class BinaryChecks
      PRE_PUBLISH = %w[TRIAGE WORKTREE INVESTIGATE REPRODUCE PLAN BUILD VERIFY].freeze
      CHECK_KEYS = %w[checks lint build_commands screen_checks verify_checks].freeze

      def initialize(state:, path_dirs:)
        @state, @path_dirs = state, path_dirs
      end

      def call
        list = [core_binaries_check]
        list << check_executables_check if config_data
        list
      end

      def on_path?(bin)
        return executable_file?(bin) if bin.start_with?("/")
        path_dirs.any? { |dir| executable_file?(File.join(dir, bin)) }
      end

      private

      attr_reader :state, :path_dirs

      def config_data = state.config_data

      def core_binaries_check
        missing, warnings = missing_core_binaries
        return Check.fail("binaries", summary: "Missing required binary: #{missing.join(', ')}", detail: missing.join("; "), fix: "Install missing executables or update PATH") if missing.any?
        return Check.warn("binaries", summary: "Optional binary not on PATH: #{warnings.join(', ')}", detail: warnings.join("; "), fix: "Install gh if using GitHub PR features") if warnings.any?
        Check.pass("binaries", summary: "Required binaries found on PATH")
      end

      def missing_core_binaries
        missing, warnings = [], []
        missing << "git" unless on_path?("git")
        check_runner_binary(missing)
        check_gh_binary(missing: missing, warnings: warnings)
        [missing, warnings]
      end

      def check_runner_binary(missing)
        runner = config_data&.fetch("runner", "claude") || "claude"
        return if runner == "scripted"
        bin = runner == "claude" ? (config_data&.fetch("claude_bin", "claude") || "claude") : runner
        missing << "#{runner} (#{bin})" unless on_path?(bin)
      end

      def check_gh_binary(missing:, warnings:)
        gh = config_data&.fetch("gh_bin", "gh") || "gh"
        return if on_path?(gh)
        gh_required? ? missing << "gh (#{gh})" : warnings << "gh (#{gh})"
      end

      def gh_required?
        return false unless config_data
        finish = config_data.dig("workflow", "finish")
        finish.nil? || !PRE_PUBLISH.include?(finish)
      end

      def check_executables_check
        missing = host_executables.reject { |bin| check_executable_present?(bin) }.uniq
        return Check.pass("check_executables", summary: "All configured check executables found") if missing.empty?
        Check.fail("check_executables", summary: "Missing check executable(s): #{missing.join(', ')}",
                                        detail: missing.join(", "), fix: "Verify check command paths and PATH entries")
      end

      def host_executables
        checks = CHECK_KEYS.flat_map { |key| executables(key) }
        spec = config_data["spec_command"]
        checks << spec.first if spec.is_a?(Array) && spec.first.is_a?(String)
        checks.reject { |bin| Sandbox::ToolEnv.bundled?(bin) } + executables("setup_commands")
      end

      def executables(key)
        Array(config_data[key]).grep(Array).map(&:first).grep(String)
      end

      def check_executable_present?(bin)
        return executable_file?(File.expand_path(bin, state.repo)) if bin.include?("/") && !bin.start_with?("/")
        on_path?(bin)
      end

      def executable_file?(path) = File.file?(path) && File.executable?(path)
    end
  end
end
