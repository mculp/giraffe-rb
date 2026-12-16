# frozen_string_literal: true

require_relative "artifact_preview"

module Giraffe
  class Observer
    # Attaches preview truncation counts and triage clause statements to verification artifact responses.
    class ArtifactExtras
      GROUPS = %w[positive_postconditions negative_face].freeze

      def self.for(run, record:, preview:, reader:)
        new(run, record: record, preview: preview, reader: reader).call
      end

      def initialize(run, record:, preview:, reader:)
        @run, @record, @preview, @reader = run, record, preview, reader
      end

      def call
        extra = {}
        extra["truncated"] = preview.truncated unless preview.truncated.empty?
        clauses = record["family"] == "verification" ? clause_statements : {}
        extra["clause_statements"] = clauses unless clauses.empty?
        extra
      end

      private

      attr_reader :run, :record, :preview, :reader

      def clause_statements
        triage = current_triage
        triage ? statements(reader.preview_for(run, record: triage)["outcome_register"]) : {}
      rescue Error, PrGraph::ContractError, SystemCallError, IOError, JSON::ParserError
        {}
      end

      def current_triage
        artifacts = run.coordinator.recorded_view(verify_blobs: false).fetch("state").fetch("artifacts")
        artifacts.reverse.find { |row| row["run_id"] == run.id && row["family"] == "triage_brief" && row["status"] == "current" }
      end

      def statements(register)
        return {} unless register.is_a?(Hash)
        GROUPS.flat_map { |group| Array(register[group]) }.each_with_object({}) do |row, map|
          map[row["id"]] = row["statement"] if row.is_a?(Hash) && row["id"] && row["statement"]
        end
      end
    end
    private_constant :ArtifactExtras
  end
end
