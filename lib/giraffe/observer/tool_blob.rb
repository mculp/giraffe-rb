# frozen_string_literal: true

require_relative "../workflows/tool_store"

module Giraffe
  class Observer
    # Reads an attempt's stored outputs. An offloaded file is read only from the attempt's own place under the
    # run directory, never through a link, and only up to the size a preview may scan.
    class ToolBlob
      def initialize(directory, record:)
        @directory, @record = directory, record
      end

      def outputs
        return unless record.key?("outputs") || safe?
        found = Workflows::ToolStore.read(directory, record: record)
        found if found.is_a?(Hash)
      end

      private

      attr_reader :directory, :record

      def safe?
        ref = File.join("tool_outputs", "#{record['attempt_id']}.json")
        record["outputs_ref"] == ref && plain?(File.join(File.realpath(directory), ref))
      rescue SystemCallError
        false
      end

      def plain?(path) = File.lstat(path).file? && File.realpath(path) == path && File.size(path) <= PrGraph::ContentScan::MAX_BYTES
    end
  end
end
