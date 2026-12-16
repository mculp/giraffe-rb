# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require_relative "../logs/event_log"
require_relative "state_store"
require_relative "usage_transcript"

module PrGraph
  module Cli
    # Claude/Cursor hook. Appends usage events only when the hook conversation has
    # a matching active pr-graph run. Fails open so telemetry can never block work.
    class UsageHook
      SESSION_PATTERN = /\A[A-Za-z0-9_-]{1,128}\z/
      ZERO_TOKENS = {"input" => 0, "cache_w5" => 0, "cache_w1" => 0, "cache_read" => 0, "output" => 0, "calls" => 0}.freeze

      def self.call(stdin: $stdin) = new(stdin: stdin).call

      def initialize(stdin:)
        @stdin = stdin
        @event_log = EventLog.new
      end

      def call
        process(stdin.read)
      rescue StandardError
        nil
      ensure
        exit 0
      end

      private

      attr_reader :stdin, :event_log

      def process(raw)
        return if raw.to_s.strip.empty?
        payload = JSON.parse(raw)
        current = active_state(payload)
        return unless current
        dispatch(raw, payload: payload, current: current)
      end

      def active_state(payload)
        session = payload.values_at("conversation_id", "session_id").compact.first
        return nil unless session.to_s.match?(SESSION_PATTERN)
        path = StateStore.active_path(session)
        return nil unless File.file?(path)
        verify_active(StateStore.read_file(path), session: session)
      end

      def verify_active(current, session:)
        return nil unless current["session"] == session && !current["events"].to_s.empty?
        FileUtils.mkdir_p(File.dirname(current["events"]))
        current
      end

      def dispatch(raw, payload:, current:)
        event_name = normalized_event_name(payload)
        return handle_stop(raw, payload: payload, current: current, event_name: event_name) if %w[stop after_agent_response].include?(event_name)
        handle_subagent_stop(raw, payload: payload, current: current) if event_name == "subagent_stop"
      end

      def normalized_event_name(payload)
        raw_name = payload.values_at("hook_event_name", "event").compact.first.to_s
        raw_name.gsub(/([a-z])([A-Z])/, '\1_\2').downcase.tr("-", "_")
      end

      def handle_stop(raw, payload:, current:, event_name:)
        unless payload["input_tokens"]
          return harvest(payload["transcript_path"], payload: payload, current: current, source: "#{StateStore.hook_product(payload)}-transcript-#{event_name}")
        end
        emit(current, event: stop_event(raw, payload: payload, current: current, event_name: event_name), unique_by: "generation_id")
      end

      def stop_event(raw, payload:, current:, event_name:)
        generation = [payload["generation_id"], payload.dig("message", "id"), payload["prompt_id"], "payload-#{Digest::SHA256.hexdigest(raw)}"].find { |v| v }
        {"e" => "usage", "node" => current.fetch("node", "ORCHESTRATOR"), "label" => current.fetch("label", "stop"),
         "model" => payload.values_at("model", "model_id").compact.first, "generation_id" => generation,
         "source" => "#{StateStore.hook_product(payload)}-hook-#{event_name}", "calls" => 1,
         "note" => "parent turn only; subagent tokens are not in this payload"}.merge(stop_token_fields(payload))
      end

      def stop_token_fields(payload)
        cache_read, cache_write, output = payload["cache_read_tokens"], payload["cache_write_tokens"], payload["output_tokens"]
        fields = {"input" => [payload["input_tokens"].to_i - cache_read.to_i - cache_write.to_i, 0].max}
        fields["cache_w5"] = cache_write.to_i if cache_write
        fields["cache_w1"] = 0 if cache_write || cache_read
        fields.merge("cache_read" => cache_read ? cache_read.to_i : nil, "output" => output ? output.to_i : nil).compact
      end

      def handle_subagent_stop(raw, payload:, current:)
        harvested = harvest(payload["agent_transcript_path"], payload: payload, current: current, source: "#{StateStore.hook_product(payload)}-transcript-subagentStop")
        return if harvested.positive?
        emit(current, event: subagent_event(raw, payload: payload, current: current), unique_by: "subagent_id")
      end

      def subagent_event(raw, payload:, current:)
        ZERO_TOKENS.merge("e" => "usage", "node" => current.fetch("node", "ORCHESTRATOR"), "duration_ms" => payload["duration_ms"],
                          "label" => [payload["subagent_type"], payload["agent_type"], current["label"], "subagent"].find { |v| v },
                          "model" => payload.values_at("model", "model_id").compact.first, "subagent_id" => subagent_id(raw, payload: payload),
                          "source" => "#{StateStore.hook_product(payload)}-hook-subagentStop", "note" => "subagentStop has no token fields; model and duration only")
      end

      def subagent_id(raw, payload:)
        transcript = payload["agent_transcript_path"].to_s
        basename = transcript.empty? ? nil : File.basename(transcript, ".jsonl")
        [payload["subagent_id"], payload["agent_id"], basename, "payload-#{Digest::SHA256.hexdigest(raw)}"].find { |v| v }
      end

      def harvest(path, payload:, current:, source:)
        UsageTranscript.new(event_log: event_log, current: current, payload: payload, source: source).harvest(path)
      end

      def emit(current, event:, unique_by:)
        event_log.emit_many(current.fetch("events"), run_id: current.fetch("run_id"),
                            session: current.fetch("session"), payloads: [event], unique_by: unique_by)
      end
    end
  end
end
