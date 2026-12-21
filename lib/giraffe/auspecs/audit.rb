# frozen_string_literal: true

require "json"
require_relative "fallback"

module Giraffe
  module Auspecs
    # The check inventory in the repository's Auspecs configuration. A plan may only pick from it, and may never
    # leave out a check it marks `always`.
    class Audit
      def self.read(path)
        document = JSON.parse(File.read(path, encoding: "UTF-8"))
        new(document.is_a?(Hash) ? document["checks"] : nil)
      rescue SystemCallError, JSON::ParserError
        raise Fallback.build("audit_invalid", detail: "the audit file is missing or is not JSON")
      end

      def initialize(checks)
        raise Fallback.build("audit_invalid", detail: "the audit needs a nonempty checks inventory") unless inventory?(checks)
        @checks = checks
      end

      def size = checks.size
      def listed?(check) = paths[check["id"]] == check["path"]
      def always_run = checks.select { |check| check["always"] }.map { |check| check["id"] }

      private

      attr_reader :checks

      def inventory?(rows)
        return false unless rows.is_a?(Array) && rows.any?
        rows.all? { |row| row.is_a?(Hash) && row.values_at("id", "path").all?(String) } && rows.uniq { |row| row["id"] } == rows
      end

      def paths = @paths ||= checks.to_h { |check| check.values_at("id", "path") }
    end
  end
end
