# frozen_string_literal: true

require_relative "../mirror_scrub"

module Giraffe
  class Observer
    # The `tool_result` document built from one tool attempt: the outputs as recorded, a selector's normalized
    # to `tests`, `fallback` and `reason`, with secrets and host paths scrubbed before anything is shown.
    class ToolContent
      # A key's header alone is redactable, and capture already redacts it, so its body or footer marks the document.
      KEY_MATERIAL = %r{PRIVATE KEY-----|\[REDACTED\]\s*(?:[\w-]+:[^\n]*\n\s*)*[A-Za-z0-9+/=]{40,}}
      def initialize(outputs, record:, identity:)
        @outputs, @record, @identity = outputs, record, identity
      end

      def raw = identity.merge({"reason_code" => record["reason_code"], "outputs" => normalized}.compact)

      def scrubbed = scrub(raw)

      # True when no redaction can be trusted to cover what is in the document.
      def private? = PrGraph::ContentScan.texts(raw).join("\n").match?(KEY_MATERIAL)

      private

      attr_reader :outputs, :record, :identity

      def normalized
        return outputs unless selection?
        tests = Array(outputs["tests"])
        outputs.merge("tests" => tests, "fallback" => outputs.fetch("fallback") { tests.empty? },
                      "reason" => outputs.fetch("reason") { record["reason_code"] }).compact
      end

      def selection? = identity["role"] == "selector" && (outputs.key?("tests") || record.key?("reason_code"))

      def scrub(value)
        return value.map { |item| scrub(item) } if value.is_a?(Array)
        return value.transform_values { |item| scrub(item) } if value.is_a?(Hash)
        value.is_a?(String) ? scrub_text(value) : value
      end

      def scrub_text(text) = MirrorScrub.scrub_detail(PrGraph::ContentScan.redact(text.scrub))
    end
  end
end
