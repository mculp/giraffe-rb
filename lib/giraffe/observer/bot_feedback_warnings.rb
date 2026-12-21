# frozen_string_literal: true

module Giraffe
  class Observer
    # Read-only projection of the BOT-FEEDBACK warning checkpoint. It shows only the latest round for the current candidate.
    class BotFeedbackWarnings
      NODE = "BOT-FEEDBACK"

      def self.project(run, state: nil, current_candidate: nil)
        new(run, state: state, current_candidate: current_candidate).project
      end

      def self.attempt_id(run, state: nil, current_candidate: nil)
        project(run, state: state, current_candidate: current_candidate).empty? ? nil : checkpoint_id(run)
      end

      def self.checkpoint_id(run)
        warning = run.state.dig("runtime", "bot_feedback_warnings")
        warning["attempt_id"] if warning.is_a?(Hash)
      end

      def initialize(run, state: nil, current_candidate: nil)
        @run, @state, @candidate = run, state, current_candidate
        load_view unless state
      end

      def project
        return {} unless current?
        {"bot_feedback_warnings" => lines, "timed_out_bot_reviewers" => reviewers}.reject { |_key, value| value.empty? }
      end

      private

      attr_reader :run, :state, :candidate

      def load_view
        view = run.coordinator.recorded_view(verify_blobs: false)
        @state = view["state"]
        @candidate = view.dig("projection", "current_candidate")
      end

      def warning
        value = run.state.dig("runtime", "bot_feedback_warnings")
        value.is_a?(Hash) ? value : {}
      end

      def current?
        return false if warning.empty? || latest.nil?
        return false unless warning["attempt_id"] == latest["attempt_id"]
        sha = warning["candidate_sha"]
        sha.nil? || candidate.nil? || sha == candidate
      end

      def latest
        state.fetch("attempts", {}).values.select { |attempt| attempt["node"] == NODE }.max_by { |attempt| attempt["start_seq"] }
      end

      def reviewers
        @reviewers ||= clean(Array(warning["timed_out_bot_reviewers"])).uniq
      end

      def lines
        timeouts = reviewers.map { |name| "Timed out waiting on #{name}" }
        errors = Array(warning["reviewer_errors"]).filter_map { |entry| error_line(entry) }
        (timeouts + errors).map { |line| PrGraph::ContentScan.redact(line).strip }.reject(&:empty?)
      end

      def error_line(entry)
        return unless entry.is_a?(Hash)
        name = text(entry["reviewer"])
        return if name.empty?
        excerpt = text(entry["excerpt"])
        excerpt.empty? ? "Account or configuration error from #{name}" : "Account or configuration error from #{name}: #{excerpt}"
      end

      def clean(values)
        values.select { |value| value.is_a?(String) }.map { |value| text(value) }.reject(&:empty?)
      end

      def text(value)
        value.is_a?(String) ? PrGraph::ContentScan.redact(value.strip).strip : ""
      end
    end
  end
end
