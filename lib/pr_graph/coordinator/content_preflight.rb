# frozen_string_literal: true

module PrGraph
  class Coordinator
    class ContentPreflight
      include Component

      PREFLIGHT_FAMILIES = %w[triage_brief repro_report verification].freeze

      def preflight_content!(metadata, content:, state:)
        family = metadata["family"]
        return unless PREFLIGHT_FAMILIES.include?(family)

        doc = parse_content!(content, metadata: metadata)
        validate_preflight!(doc, metadata: metadata, state: state)
      end

      private

      def parse_content!(content, metadata:)
        family = metadata["family"]
        error!("#{family} must use application/json content") unless metadata["content_type"] == "application/json"
        doc = parse_json!(content, family: family)
        error!("#{family} content must be a JSON object") unless doc.is_a?(Hash)
        doc
      end

      def parse_json!(content, family:)
        JSON.parse(content.to_s)
      rescue JSON::ParserError => e
        error!("#{family} content is invalid JSON: #{e.message}")
      end

      def validate_preflight!(doc, metadata:, state:)
        return runtime.outcome_contract.validate_register!(doc) if metadata["family"] == "triage_brief"

        triage = runtime.artifact_index.current_artifacts(state, family: "triage_brief")
        return unless triage.one?

        validate_against_triage!(doc, metadata: metadata, state: state, triage: triage.first)
      end

      def validate_against_triage!(doc, metadata:, state:, triage:)
        brief = runtime.artifact_index.read_structured_artifact!(triage)
        clauses = runtime.outcome_contract.validate_register!(brief).fetch("clause_ids")
        return validate_repro!(doc, metadata: metadata, clauses: clauses) if metadata["family"] == "repro_report"

        runtime.verification_preflight.validate!(doc, metadata: metadata, state: state, clauses: clauses)
      end

      def validate_repro!(doc, metadata:, clauses:)
        runtime.repro_contract.validate_report!(doc, clause_ids: clauses, input_sha: metadata["input_sha"])
        nil
      end
    end
  end
end
