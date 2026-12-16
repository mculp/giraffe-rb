# frozen_string_literal: true

require "digest"
require "json"
require_relative "../content/content_scan"

module PrGraph
  module Records
    Attachment = Data.define(:key, :label, :kind, :precedence, :content, :sha, :withheld, :section) do
      def self.build(identity, content:, section:)
        json = JSON.generate(content)
        new(**identity.to_h, content: content, sha: Digest::SHA256.hexdigest(json),
            withheld: ContentScan.violation(content, json), section: section)
      end

      def log? = section == "logs"
      def withholding = {"record" => label, "key" => key, "reason" => withheld}
    end

    AttachmentIdentity = Data.define(:key, :label, :kind, :precedence)

    class BlobAttachment
      def initialize(row, base:)
        @row, @base = row, base
      end

      def record
        raw = read_blob
        content = decode(raw)
        entry = Attachment.build(identity, content: {"record" => metadata, "content" => content}, section: "artifacts")
        reason = withholding(raw, content: content)
        reason ? entry.with(withheld: reason) : entry
      end

      private

      attr_reader :row, :base

      def identity
        family = row.fetch("family")
        AttachmentIdentity.new(row.fetch("artifact_id"), family, "pr-graph-#{family.tr('_', '-')}", row.fetch("seq"))
      end

      def metadata = row.except("v", "run_id", "session", "e", "content_ref")

      def read_blob
        id = row.fetch("artifact_id").to_s
        ref = "#{File.basename(base)}.artifacts/#{id}.blob"
        path = File.join(File.dirname(base), ref)
        return unless id.match?(/\A[\w-]+\z/) && row["content_ref"] == ref && File.file?(path)
        verified_bytes(path)
      end

      def verified_bytes(path)
        raw = File.binread(path)
        raw.force_encoding(Encoding::UTF_8) if Digest::SHA256.hexdigest(raw) == row["content_sha256"]
      end

      def decode(raw)
        return unless raw&.valid_encoding?
        row["content_type"].to_s.include?("json") ? JSON.parse(raw) : {"text" => raw}
      rescue JSON::ParserError
        {"text" => raw}
      end

      def withholding(raw, content:)
        return "its content file is missing or does not match its record" unless raw
        "its content is not text" if content.nil?
      end
    end

    class RecordSource
      attr_reader :events, :start

      def initialize(events_path)
        @events_path, @base = events_path, events_path.sub(/\.jsonl\z/, "")
        @events = jsonl(events_path)
        @start = @events.find { |event| event["e"] == "run_start" }
      end

      def failures = optional_log("#{base}.failures.jsonl")
      def state_path = "#{base}.temper-record.json"
      def publication = events.reverse.find { |event| event["e"] == "publish" }
      def done? = events.any? { |event| event["e"] == "done" }

      def attachments
        logs = {"event-log" => events_path, "failure-log" => "#{base}.failures.jsonl"}
        logs.filter_map { |key, path| attach_log(key, path: path) } + artifacts
      end

      private

      attr_reader :events_path, :base

      def attach_log(key, path:)
        return unless File.file?(path)
        identity = AttachmentIdentity.new(key, key.tr("-", " "), "pr-graph-#{key}", 0)
        Attachment.build(identity, content: {"events" => jsonl(path)}, section: "logs")
      end

      def artifacts
        optional_log("#{base}.artifacts.jsonl").filter_map do |row|
          BlobAttachment.new(row, base: base).record if row["e"] == "artifact"
        end
      end

      def optional_log(path) = File.file?(path) ? jsonl(path) : []
      def jsonl(path) = File.readlines(path).map { |row| JSON.parse(row) }
    end
  end
end
