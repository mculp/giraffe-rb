# frozen_string_literal: true

require_relative "../command"
require_relative "../errors"

module Giraffe
  module Runners
    # Formats Claude runner failures, adding actionable sandbox hints only when a sandboxed call hits a sandbox denial.
    class ClaudeFailure
      SANDBOX_DENIAL = /sandbox|operation not permitted|read-only file system|permission denied|eacces|eperm|alloweddomains|blocked by proxy|failifunavailable/i
      SANDBOX_HINT = %( (BUILD sandbox blocked access; add needed paths to shell_writes, hosts to shell_domains, or set "build_sandbox": "off" in giraffe.json))

      def self.for_result(step:, result:, doc:, profile:)
        new(step: step, result: result, profile: profile).for_result(doc)
      end

      def self.malformed(step:, result:, profile:)
        new(step: step, result: result, profile: profile).malformed
      end

      def initialize(step:, result:, profile:)
        @step, @result, @profile = step, result, profile
      end

      def for_result(doc)
        reason = [doc["result"], result["stderr"], doc["subtype"], result["status"]].find { |value| !value.to_s.strip.empty? }
        kind = doc["subtype"] == "error_max_turns" ? MaxTurns : Error
        hint = sandbox_hint(reason.to_s, result["stderr"].to_s)
        kind.new("Claude #{step} did not return a successful structured result: #{Command.tail(reason.to_s)}#{hint}")
      end

      def malformed
        stderr = result["stderr"].to_s
        return Error.new("Claude #{step} sandbox failed: #{Command.tail(stderr)}#{SANDBOX_HINT}") if profile.sandboxed? && denial?(stderr)
        return Error.new("Claude #{step} failed (exit #{result['status']}): #{Command.tail(stderr)}") if !result["status"].to_i.zero? && !stderr.strip.empty?
        InvalidOutput.new("Claude returned malformed JSON")
      end

      private

      attr_reader :step, :result, :profile

      def sandbox_hint(*texts)
        return "" unless profile.sandboxed? && texts.any? { |text| denial?(text) }
        SANDBOX_HINT
      end

      def denial?(text) = text.match?(SANDBOX_DENIAL)
    end
  end
end
