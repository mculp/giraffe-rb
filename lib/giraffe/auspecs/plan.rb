# frozen_string_literal: true

require "json"
require_relative "fallback"

module Giraffe
  module Auspecs
    # A Plan v1 document whose shape has been checked, so its readers can rely on every field being there.
    class Plan
      VERSION = 1
      FIELDS = {"refs" => Hash, "mode" => String, "totalChecks" => Integer, "fallback" => Array, "selectedChecks" => Array}.freeze

      def self.parse(stdout)
        document = JSON.parse(stdout)
        raise Fallback.build("plan_malformed", detail: "the plan is not a JSON object") unless document.is_a?(Hash)
        new(document)
      rescue JSON::ParserError
        raise Fallback.build("plan_malformed", detail: "the planner did not print JSON")
      end

      def initialize(document)
        @document = document
        supported!
        shaped!
      end

      def refs = document["refs"]
      def mode = document["mode"]
      def total = document["totalChecks"]
      def causes = document["fallback"]
      def checks = document["selectedChecks"]

      private

      attr_reader :document

      def supported!
        version = document["version"]
        raise Fallback.build("plan_unsupported", detail: "plan version #{version.inspect}, expected #{VERSION}") unless version.eql?(VERSION)
      end

      def shaped!
        wrong = FIELDS.reject { |name, type| document[name].is_a?(type) }.keys
        raise Fallback.build("plan_malformed", detail: "missing or mistyped #{wrong.join(', ')}") if wrong.any?
        raise Fallback.build("plan_malformed", detail: "a selected check has no id, path or reasons") unless checks.all? { |row| check?(row) }
      end

      def check?(row)
        return false unless row.is_a?(Hash) && row.values_at("id", "path").all?(String)
        reasons = row["reasons"]
        reasons.is_a?(Array) && reasons.any? && reasons.all? { |reason| reason.is_a?(Hash) && reason["code"].is_a?(String) }
      end
    end
  end
end
