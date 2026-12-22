# frozen_string_literal: true

require "digest"
require_relative "catalog"
require_relative "artifact_preview"
require_relative "tool_results"
require_relative "triage_clauses"

module Giraffe
  class Observer
    # Evidence is addressed by its IDs inside an operator-selected local journal.
    class Artifact
      class Unavailable < Error; end

      MAX_BYTES = PrGraph::ContentScan::MAX_BYTES

      def initialize(directory, index: RecordIndex.new)
        @directory, @index = directory, index
      end

      def read(run_id, artifact_id:) = safely { read_artifact(run_id, artifact_id: artifact_id) }

      def preview_for(run, record:)
        _rec, bytes = evidence_for(run, artifact_id: record.fetch("artifact_id"))
        ArtifactPreview.new(record.fetch("family"), source: parse(record, bytes: bytes)).content || {}
      end

      private

      attr_reader :directory, :index

      def read_artifact(run_id, artifact_id:)
        raise Unavailable, "artifact_unavailable" unless uuid?(run_id) && uuid?(artifact_id)
        run = open_run(run_id)
        tool_result(run, artifact_id: artifact_id) || journal_artifact(run, artifact_id: artifact_id)
      end

      def tool_result(run, artifact_id:)
        found = ToolResults.new(run).find(artifact_id)
        found && (found.response || raise(Unavailable, "artifact_unavailable"))
      end

      def journal_artifact(run, artifact_id:)
        record, bytes = evidence_for(run, artifact_id: artifact_id)
        response(run, record: record, bytes: bytes)
      end

      def safely
        yield
      rescue Unavailable
        raise
      rescue PrGraph::ContractError, Error, SystemCallError, IOError, JSON::ParserError, EncodingError, ArgumentError, KeyError, TypeError, NoMethodError
        raise Unavailable, "artifact_unavailable", cause: nil
      end

      def uuid?(id)
        id.is_a?(String) && PrGraph::EventLog::UUID.match?(id)
      end

      def open_run(run_id)
        root = File.realpath(directory)
        catalog = Catalog.new(root)
        catalog.rows
        catalog.open(run_id)
      end

      def evidence_for(run, artifact_id:)
        Blob.new(run, artifact_id: artifact_id).read { index.lookup(run, artifact_id: artifact_id) }
      end

      class RecordIndex
        def lookup(run, artifact_id:)
          record = run.coordinator.recorded_view(verify_blobs: false).fetch("state").fetch("artifacts").find do |row|
            row["run_id"] == run.id && row["artifact_id"] == artifact_id
          end
          record || raise(Unavailable, "artifact_unavailable")
        end
      end

      def response(run, record:, bytes:)
        preview = ArtifactPreview.new(record.fetch("family"), source: parse(record, bytes: bytes))
        content = preview.content || raise(Unavailable, "artifact_large")
        raise Unavailable, "artifact_private" if content.empty?
        record.slice("run_id", "artifact_id", "family", "content_sha256", "content_bytes")
          .merge("schema_version" => 1, "content" => content, "limited" => preview.limited?(content), **ArtifactExtras.for(run, record: record, preview: preview, reader: self))
      end

      def parse(record, bytes:)
        check_format!(record)
        raise Unavailable, "artifact_unavailable" unless bytes.force_encoding(Encoding::UTF_8).valid_encoding?
        source = decode(bytes)
        reject_private!(source, bytes: bytes)
        source
      end

      def check_format!(record)
        return if record["content_type"] == "application/json" && ArtifactPreview.supports?(record["family"])
        raise Unavailable, "artifact_unavailable"
      end

      def decode(bytes)
        source = JSON.parse(bytes)
        raise Unavailable, "artifact_unavailable" unless source.is_a?(Hash) && !source.empty?
        source
      end

      def reject_private!(source, bytes:)
        if PrGraph::ContentScan::SECRET.match?(bytes) || PrGraph::ContentScan.violation(source, bytes)
          raise Unavailable, "artifact_private"
        end
      end

      class Blob
        def initialize(run, artifact_id:)
          @run, @artifact_id = run, artifact_id
        end

        def read(&record_lookup)
          path = blob_path
          record, bytes = read_blob(path, &record_lookup)
          verify!(record, bytes: bytes)
          [record, bytes]
        end

        private

        attr_reader :run, :artifact_id

        def blob_path
          directory = File.join(File.dirname(run.path), "run.artifacts")
          raise Unavailable, "artifact_unavailable" unless File.realpath(directory) == directory
          File.join(directory, "#{artifact_id}.blob")
        end

        def read_blob(path)
          File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
            check_file!(file, path: path)
            [yield, bounded_bytes(file)]
          end
        end

        def check_file!(file, path:)
          stat = file.stat
          raise Unavailable, "artifact_unavailable" unless stat.file? && stat.nlink == 1
          raise Unavailable, "artifact_unavailable" unless File.realpath(path) == path && File.identical?(path, file)
          raise Unavailable, "artifact_large" if stat.size > MAX_BYTES
        end

        def bounded_bytes(file)
          bytes = file.binmode.read(MAX_BYTES + 1) || "".b
          raise Unavailable, "artifact_large" if bytes.bytesize > MAX_BYTES
          bytes
        end

        def verify!(record, bytes:)
          raise Unavailable, "artifact_unavailable" unless record["content_ref"] == "run.artifacts/#{record['artifact_id']}.blob"
          raise Unavailable, "artifact_unavailable" unless record["content_bytes"] == bytes.bytesize
          raise Unavailable, "artifact_unavailable" unless record["content_sha256"] == Digest::SHA256.hexdigest(bytes)
        end
      end
      private_constant :Blob
    end
  end
end
