# frozen_string_literal: true

module PrGraph
  class Coordinator
    class EventProjection
      include Component

      def initialize(events)
        @events = events
      end

      def to_h
        {"events" => events, "attempts" => attempts, "outcomes" => outcomes, "wakes" => wakes,
         "edges" => edges, "published" => published, "terminal" => terminal?}
      end

      private

      attr_reader :events

      def attempts
        selected("node").each_with_object({}) { |event, indexed| project_attempt(event, indexed: indexed) }
      end

      def project_attempt(event, indexed:)
        attempt = indexed[event["attempt_id"]] ||= started(event)
        return unless event["phase"] == "done"

        attempt["state"] = "closed"
        attempt["done_seq"] = event["seq"]
      end

      def started(event)
        {"attempt_id" => event["attempt_id"], "node" => event["node"], "iteration" => event["iteration"],
         "label" => event["label"], "state" => "open", "start_seq" => event["seq"]}
      end

      def outcomes
        selected("outcome").each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |event, grouped|
          grouped[event["attempt_id"]] << event
        end
      end

      def wakes = selected("wake").to_h { |event| [event["wake_id"], event] }
      def edges = selected("edge")
      def published = events.reverse_each.find { |event| event["e"] == "publish" }
      def terminal? = events.any? { |event| event["e"] == "done" }

      def selected(type)
        events.select { |event| event["e"] == type }
      end
    end
  end
end
