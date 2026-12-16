# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require_relative "../logs/event_log"
require_relative "state_store"

module PrGraph
  module Cli
    class UsageTranscript
      def initialize(event_log:, current:, payload:, source:)
        @event_log, @current, @payload, @source = event_log, current, payload, source
      end

      def harvest(path)
        return 0 unless File.file?(path.to_s)
        messages, offset, checkpoint = read_messages(path)
        events = messages.map { |message_id, message| build_event(message_id, message: message) }
        return persist_empty(checkpoint, offset: offset) if events.empty?
        emit_and_checkpoint(events, checkpoint: checkpoint, offset: offset)
      end

      private

      attr_reader :event_log, :current, :payload, :source

      def persist_empty(checkpoint, offset:)
        write_checkpoint(checkpoint, offset: offset)
        0
      end

      def emit_and_checkpoint(events, checkpoint:, offset:)
        additions = event_log.emit_many(current.fetch("events"), run_id: current.fetch("run_id"),
                                        session: current.fetch("session"), payloads: events, unique_by: "generation_id")
        write_checkpoint(checkpoint, offset: offset)
        additions.length
      end

      def checkpoint_path(path)
        digest = Digest::SHA256.hexdigest(File.expand_path(path))
        File.join(StateStore.root, "checkpoints", current.fetch("session"), digest)
      end

      def write_checkpoint(path, offset:)
        FileUtils.mkdir_p(File.dirname(path))
        tmp = "#{path}.#{Process.pid}.tmp"
        File.open(tmp, File::WRONLY | File::CREAT | File::TRUNC, 0o600) { |file| write_sync(file, text: offset.to_s) }
        File.rename(tmp, path)
      end

      def write_sync(file, text:)
        file.write(text)
        file.flush
        file.fsync
      end

      def read_messages(path)
        checkpoint = checkpoint_path(path)
        offset = clamped_offset(checkpoint, size: File.size(path))
        data = read_from(path, offset: offset)
        cut = data.rindex("\n")
        cut ? [parse_messages(data.byteslice(0, cut + 1)), offset + cut + 1, checkpoint] : [{}, offset, checkpoint]
      end

      def clamped_offset(checkpoint, size:)
        return 0 unless File.file?(checkpoint)
        offset = Integer(File.read(checkpoint), exception: false) || 0
        offset.negative? || offset > size ? 0 : offset
      end

      def read_from(path, offset:)
        File.open(path, "rb") do |file|
          file.seek(offset)
          file.read
        end
      end

      def parse_messages(chunk)
        chunk.each_line.each_with_object({}) do |line, messages|
          message = assistant_message(line)
          messages[message["id"]] = message if message
        end
      end

      def assistant_message(line)
        record = JSON.parse(line)
        message = record["message"]
        message if record["type"] == "assistant" && message.is_a?(Hash) && message["usage"].is_a?(Hash) && message["id"]
      rescue JSON::ParserError
        nil
      end

      def build_event(message_id, message:)
        usage = message["usage"]
        cache_w5, cache_w1 = cache_writes(usage)
        base_fields(message_id, model: message["model"]).merge(token_fields(usage, cache_w5: cache_w5, cache_w1: cache_w1))
      end

      def base_fields(message_id, model:)
        {"e" => "usage", "node" => current.fetch("node", "ORCHESTRATOR"), "model" => model, "generation_id" => message_id, "calls" => 1,
         "label" => [payload["subagent_type"], payload["agent_type"], current["label"], "assistant"].find { |v| v },
         "subagent_id" => payload.values_at("subagent_id", "agent_id").compact.first, "source" => source, "duration_ms" => payload["duration_ms"],
         "note" => "usage harvested from Claude transcript; repeated message ids deduplicated"}
      end

      def token_fields(usage, cache_w5:, cache_w1:)
        {"input" => usage.fetch("input_tokens", 0).to_i, "cache_w5" => cache_w5.to_i, "cache_w1" => cache_w1.to_i,
         "cache_read" => usage.fetch("cache_read_input_tokens", 0).to_i, "output" => usage.fetch("output_tokens", 0).to_i}
      end

      def cache_writes(usage)
        creation = usage["cache_creation"].is_a?(Hash) ? usage["cache_creation"] : {}
        w5, w1 = creation["ephemeral_5m_input_tokens"], creation["ephemeral_1h_input_tokens"]
        return [w5, w1] unless w5.nil? && w1.nil?
        fallback = usage["cache_creation_input_tokens"]
        [fallback, fallback ? 0 : nil]
      end
    end
  end
end
