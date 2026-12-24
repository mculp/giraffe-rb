# frozen_string_literal: true

require_relative "blocked_tools"
require_relative "check"

module Giraffe
  class Doctor
    # Warns when a command Seatbelt will confine invokes a tool the sandbox commonly blocks. Never fails.
    class SandboxAdvisories
      def initialize(data) = @data = data

      def call
        found = confined_commands.filter_map { |key, argv| describe(key, argv: argv) }.uniq
        return [] if found.empty?
        [warning(found)]
      end

      private

      attr_reader :data

      def warning(found)
        Check.warn("sandbox_commands", summary: "Sandboxed commands may be blocked by Seatbelt",
                                       detail: "Browser, IPC or local-socket tools in: #{found.join(', ')}",
                                       fix: "List checks or lint argv in unsandboxed_checks, or set sandbox_checks: false")
      end

      def describe(key, argv:)
        tool = BlockedTools.find(argv)
        "#{key} (#{tool})" if tool
      end

      def confined_commands = listed_commands + spec_commands + tool_commands

      def listed_commands
        exempt = data.fetch("unsandboxed_checks", [])
        %w[checks lint verify_checks].flat_map do |key|
          (data.fetch(key, []) - exempt).map { |argv| [key, argv] }
        end
      end

      def spec_commands = [["spec_command", data.fetch("spec_command", [])]]

      def tool_commands
        data.fetch("workflow_tools", {}).filter_map do |label, tool|
          ["workflow_tools.#{label}", tool["argv"]] unless tool.dig("capabilities", "network") == true
        end
      end
    end
  end
end
