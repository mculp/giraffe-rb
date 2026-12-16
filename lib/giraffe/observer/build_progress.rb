# frozen_string_literal: true

require_relative "../../../scripts/content_scan"
require_relative "../../../scripts/event_log"
require_relative "artifact_preview"

module Giraffe
  class Observer
    # Extracts safe BUILD slice commits, latest blocking review findings, and live CI-WATCH poll progress.
    class BuildProgress
      MAX_FINDINGS = 10
      MAX_REASON = 240
      CI_FIELDS = %w[polls max_polls passed pending failed elapsed_seconds observed_at].freeze

      def self.commits(run, attempt_id:)
        prefix = "build:#{attempt_id}:"
        run.state.dig("runtime", "build_commits").to_h.filter_map do |key, sha|
          next unless key.start_with?(prefix) && sha.is_a?(String) && PrGraph::EventLog::GIT_SHA.match?(sha)
          {"unit" => key.delete_prefix(prefix), "sha" => sha}
        end
      end

      def self.blocking_findings(run, attempt_id:)
        review = latest_review(run, attempt_id: attempt_id)
        return [] unless review
        Array(review["findings"]).select { |row| row.is_a?(Hash) && row["severity"] == "blocking" }
                                 .first(MAX_FINDINGS).filter_map { |row| safe_finding(row) }
      end

      def self.ci_progress(run, attempt_id:)
        record = run.state.dig("runtime", "ci_watch_progress")
        return unless record.is_a?(Hash) && record["attempt_id"] == attempt_id
        record.slice(*CI_FIELDS).compact
      end

      def self.latest_review(run, attempt_id:)
        reviews = run.state.dig("runtime", "calls").to_h.values.filter_map { |entry| review_output(entry, attempt_id: attempt_id) }
        reviews.last
      end

      def self.review_output(entry, attempt_id:)
        return unless entry.is_a?(Hash) && entry["role"] == "review" && entry["attempt"] == attempt_id
        output = entry["output"]
        output if output.is_a?(Hash) && output.fetch("questions", []).empty?
      end

      def self.safe_finding(row)
        reason = safe_text(row["reason"], limit: MAX_REASON)
        return unless reason
        {"id" => safe_text(row["id"], limit: 64), "file" => safe_text(row["file"], limit: 160), "reason" => reason}.compact
      end

      def self.safe_text(value, limit:)
        return unless value.is_a?(String) && !value.strip.empty?
        clean = PrGraph::ContentScan.redact(value.strip)
        return if ArtifactPreview::ABSOLUTE_PATH.match?(clean)
        clean.bytesize <= limit ? clean : clean.byteslice(0, limit - 3).scrub("") + "…"
      end

      private_class_method :latest_review, :review_output, :safe_finding, :safe_text
    end
    private_constant :BuildProgress
  end
end
