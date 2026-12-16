# frozen_string_literal: true

module Giraffe
  class Observer
    class EventPage
      EVENT_FIELDS = %w[seq ts e node phase iteration kind pass n from to pr candidate_sha attempt_id].freeze
      PAGE = 100

      def initialize(state)
        @events = state.fetch("events")
        @attempts = state.fetch("attempts")
      end

      def after(after)
        after ||= [events.length - PAGE, 0].max
        raise Error, "event cursor is outside this run" unless after.is_a?(Integer) && after.between?(0, events.length)
        page = events.slice(after, PAGE).map { |row| public_event(row) }
        {"after" => after, "next_cursor" => after + page.size, "events" => page}
      end

      private

      attr_reader :events, :attempts

      def public_event(row)
        fields = row.slice(*EVENT_FIELDS)
        return fields.merge("note" => row["note"]) if row["e"] == "node" && row["phase"] == "partial" && row["node"] == "CI-WATCH" && row["note"].is_a?(String)
        return fields.merge(public_activity(row)) if PrGraph::EventLog::ACTIVITY_EVENTS.include?(row["e"])
        return fields unless row["e"] == "edge" && row["to"] == "BUILD"
        fields.merge(row.slice("finding_id", "from_attempt_id"), "reason" => Diagnostics.edge_reason(row))
      end

      def public_activity(row)
        preview = ArtifactPreview.new("verification", source: {"reason" => PrGraph::ContentScan.redact(row["reason"].to_s)}).content
        row.slice("role", "status", "question_id", "call_id").merge("node" => attempts.dig(row["attempt_id"], "node"), "reason" => preview["reason"]).compact
      end
    end
    private_constant :EventPage
  end
end
