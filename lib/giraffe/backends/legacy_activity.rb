# frozen_string_literal: true

require "json"
require_relative "../shapes"

module Giraffe
  module Backends
    # A Temper run pinned before activity events keeps its enforcing event kind. The older schema
    # can carry the new telemetry in a usage note without changing sequence numbers or transition IDs.
    module LegacyActivity
      SOURCE = "giraffe-harness-activity-v1"
      ENVELOPE = %w[v run_id seq ts session].freeze

      def self.encode(content)
        content.merge("events" => content.fetch("events").map { |event| encode_event(event) })
      end

      def self.decode(content)
        content.merge("events" => content.fetch("events").map { |event| decode_event(event) })
      end

      def self.encode_event(event)
        return event unless PrGraph::EventLog::ACTIVITY_EVENTS.include?(event["e"])
        event.slice(*ENVELOPE).merge("e" => "usage", "node" => "ORCHESTRATOR", "source" => SOURCE,
                                     "calls" => 0, "note" => JSON.generate(event.except(*ENVELOPE)))
      end

      def self.decode_event(event)
        return event unless event["e"] == "usage" && event["source"] == SOURCE
        payload = decode_note(event.fetch("note", "null"))
        payload.merge(event.slice(*ENVELOPE))
      end

      def self.decode_note(note)
        payload = JSON.parse(note)
        raise PrGraph::Store::Error, "invalid mirrored activity" unless payload.is_a?(Hash) && PrGraph::EventLog::ACTIVITY_EVENTS.include?(payload["e"])
        payload
      rescue JSON::ParserError
        raise PrGraph::Store::Error, "invalid mirrored activity"
      end
    end
  end
end
