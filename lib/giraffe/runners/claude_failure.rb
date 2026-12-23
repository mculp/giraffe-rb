# frozen_string_literal: true

require_relative "../command"
require_relative "../errors"
require_relative "../../pr_graph/content/content_scan"

module Giraffe
  module Runners
    # Formats Claude runner failures, adding actionable sandbox hints only when a sandboxed call hits a sandbox denial.
    class ClaudeFailure
      SANDBOX_DENIAL = /sandbox|operation not permitted|read-only file system|permission denied|eacces|eperm|alloweddomains|blocked by proxy|failifunavailable/i
      SANDBOX_HINT = %( (BUILD sandbox blocked access; add needed paths to shell_writes, hosts to shell_domains, or set "build_sandbox": "off" in giraffe.json))

      # Subtypes that name no cause, so what claude printed to stderr is still worth showing.
      GENERIC_SUBTYPES = ["", "success", "error_during_execution"].freeze
      WARNING = /^[ \t]*⚠.*$/
      NOTE_CHARS = 500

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
        reason = reason_for(doc)
        kind = doc["subtype"] == "error_max_turns" ? MaxTurns : Error
        hint = sandbox_hint(reason, diagnostics)
        kind.new("Claude #{step} did not return a successful structured result: #{Command.tail(reason)}#{hint}")
      end

      def malformed
        stderr = result["stderr"].to_s
        return Error.new("Claude #{step} sandbox failed: #{Command.tail(stderr)}#{SANDBOX_HINT}") if profile.sandboxed? && denial?(stderr)
        return Error.new("Claude #{step} failed (exit #{result['status']}): #{Command.tail(stderr)}") if !result["status"].to_i.zero? && !stderr.strip.empty?
        InvalidOutput.new("Claude returned malformed JSON")
      end

      private

      attr_reader :step, :result, :profile

      # Claude's own words, then the subtype it stopped with. Stderr adds to a generic subtype and never replaces one.
      def reason_for(doc)
        words, subtype = doc.values_at("result", "subtype").map { |value| value.to_s.strip }
        return words unless words.empty?
        GENERIC_SUBTYPES.include?(subtype) ? generic_reason(subtype) : subtype
      end

      def generic_reason(subtype)
        note = stderr_note
        return subtype.empty? ? result["status"].to_s : subtype if note.empty?
        subtype == "error_during_execution" ? "#{subtype} (stderr: #{note})" : note
      end

      # Stderr without the warnings claude prints on calls that go on to work.
      def diagnostics = result["stderr"].to_s.gsub(WARNING, "").strip

      def stderr_note
        text = PrGraph::ContentScan.redact(diagnostics)
        text[-NOTE_CHARS..] || text
      end

      def sandbox_hint(*texts)
        return "" unless profile.sandboxed? && texts.any? { |text| denial?(text) }
        SANDBOX_HINT
      end

      def denial?(text) = text.match?(SANDBOX_DENIAL)
    end
  end
end
