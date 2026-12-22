# frozen_string_literal: true

require_relative "../mirror_scrub"

module Giraffe
  class Observer
    # The `tool_result` document built from one tool attempt: the outputs as recorded, a selector's normalized
    # to `tests`, `fallback` and `reason`, with secrets and host paths scrubbed before anything is shown.
    class ToolContent
      # Capture already redacts a key's header and leaves its body, in whatever layout the tool printed it. So a
      # private key footer, or a redaction beside a long mixed-case base64 run, withholds the whole document.
      KEY_MARKER = /PRIVATE KEY(?: BLOCK)?-----/
      BASE64_RUN = %r{[A-Za-z0-9+/]{40,}}

      # `ports` names the outputs other steps are linked to; a selector with no link offers its `tests`.
      def initialize(outputs, record:, identity:, ports:)
        @outputs, @record, @identity, @ports = outputs, record, identity, ports
      end

      def raw = identity.merge({"reason_code" => record["reason_code"], "outputs" => normalized}.compact)

      def scrubbed = scrub(raw)

      # True when no redaction can be trusted to cover what is in the document.
      def private?
        text = PrGraph::ContentScan.texts(raw).join("\n")
        text.match?(KEY_MARKER) || (text.include?("[REDACTED]") && text.scan(BASE64_RUN).any? { |run| mixed?(run) })
      end

      private

      attr_reader :outputs, :record, :identity, :ports

      def normalized
        return outputs unless selection?
        outputs.merge({"tests" => tests, "fallback" => fallback, "reason" => outputs.fetch("reason") { record["reason_code"] }}.compact)
      end

      def selection? = identity["role"] == "selector" && (!offered.empty? || record.key?("reason_code"))
      def offered = (ports.empty? ? ["tests"] : ports).select { |port| outputs.key?(port) }
      def tests = offered.flat_map { |port| Array(outputs[port]) }

      # A proposal can still be refused by the step that reads it, so "no fallback" is only ever the tool's own claim.
      def fallback = outputs.fetch("fallback") { true if tests.empty? }

      def mixed?(run) = [/[a-z]/, /[A-Z]/, /\d/].all? { |kind| run.match?(kind) }

      def scrub(value)
        return value.map { |item| scrub(item) } if value.is_a?(Array)
        return value.transform_values { |item| scrub(item) } if value.is_a?(Hash)
        value.is_a?(String) ? scrub_text(value) : value
      end

      def scrub_text(text) = MirrorScrub.scrub_detail(PrGraph::ContentScan.redact(text.scrub))
    end
  end
end
