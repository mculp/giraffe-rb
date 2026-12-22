# frozen_string_literal: true

require "digest"
require "json"
require_relative "artifact_preview"
require_relative "tool_blob"
require_relative "tool_content"

module Giraffe
  class Observer
    # One tool attempt's stored outputs, shown as a `tool_result` artifact addressed by the attempt ID.
    class ToolResult
      FAMILY = "tool_result"

      def initialize(run, record:, tool:, ports:)
        @run, @record, @tool, @ports = run, record, tool, ports
      end

      def id = record["attempt_id"]

      # A metadata-only artifact row. Content is read on request.
      def listing
        {"artifact_id" => id, "family" => FAMILY, "attempt_id" => id, "candidate_sha" => record["candidate_sha"],
         "status" => "current", "stale" => false, "content_sha256" => digest,
         "integrity" => {"state" => outputs ? "verified" : "unavailable", "run_id" => run.id, "attempt_id" => id},
         "preview_available" => !content.nil?}.compact
      end

      # The bounded selection a run inspector reads straight from a selector node, or nil for any other tool.
      def selector
        return unless role == "selector" && content&.dig("outputs", "tests")
        truncated = preview.truncated
        {"role" => role, "tool" => tool}.merge(content.fetch("outputs"), truncated.empty? ? {} : {"truncated" => truncated})
      end

      def refusal = outputs && document.private? ? "artifact_private" : "artifact_unavailable"

      # The `artifact` command's answer, or nil when the outputs cannot be read or previewed.
      def response
        return unless content
        {"schema_version" => 1, "run_id" => run.id, "artifact_id" => id, "family" => FAMILY,
         "content_sha256" => digest, "content_bytes" => JSON.generate(outputs).bytesize,
         "content" => content, "limited" => content != document.raw}.merge(truncation)
      end

      private

      attr_reader :run, :record, :tool, :ports

      def role = run.state.dig("config", "workflow_tools", tool, "role")
      def outputs = @outputs ||= ToolBlob.new(run.directory, record: record).outputs
      def digest = record.fetch("outputs_sha256") { outputs && Digest::SHA256.hexdigest(JSON.generate(outputs)) }
      def identity = {"tool" => tool, "role" => role}.compact
      def document = ToolContent.new(outputs, record: record, identity: identity, ports: ports)
      def preview = @preview ||= ArtifactPreview.new(FAMILY, source: document.scrubbed)
      def content = outputs && !document.private? ? preview.content : nil
      def truncation = preview.truncated.then { |rows| rows.empty? ? {} : {"truncated" => rows} }
    end
  end
end
