# frozen_string_literal: true

require "digest"
require_relative "catalog"
require_relative "artifact_preview"
require_relative "triage_clauses"

module Giraffe
  class Observer
    # Evidence is addressed by its IDs inside an operator-selected local journal.
    class Artifact
      class Unavailable < Error; end

      MAX_BYTES = PrGraph::ContentScan::MAX_BYTES

      def initialize(directory)
        @directory = directory
      end

      def read(run_id, artifact_id) = safely { read_artifact(run_id, artifact_id) }

      def preview_for(run, record)
        _rec, bytes = read_evidence(run, record.fetch("artifact_id"))
        ArtifactPreview.new(record.fetch("family"), parse(record, bytes)).content || {}
      end

      private

      def read_artifact(run_id, artifact_id)
        raise Unavailable, "artifact_unavailable" unless uuid?(run_id) && uuid?(artifact_id)
        run = open_run(run_id)
        record, bytes = read_evidence(run, artifact_id)
        response(run, record, bytes)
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
        root = File.realpath(@directory)
        catalog = Catalog.new(root)
        catalog.rows
        catalog.open(run_id)
      end

      def read_evidence(run, artifact_id)
        path = blob_path(run, artifact_id)
        record, bytes = read_blob(path) { recorded_artifact(run, artifact_id) }
        verify!(record, bytes)
        [record, bytes]
      end

      def blob_path(run, artifact_id)
        directory = File.join(File.dirname(run.path), "run.artifacts")
        raise Unavailable, "artifact_unavailable" unless File.realpath(directory) == directory
        File.join(directory, "#{artifact_id}.blob")
      end

      def read_blob(path)
        File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
          check_file!(file, path)
          [yield, bounded_bytes(file)]
        end
      end

      def check_file!(file, path)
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

      def recorded_artifact(run, artifact_id)
        record = run.coordinator.recorded_view(verify_blobs: false).fetch("state").fetch("artifacts").find do |row|
          row["run_id"] == run.id && row["artifact_id"] == artifact_id
        end
        record || raise(Unavailable, "artifact_unavailable")
      end

      def verify!(record, bytes)
        raise Unavailable, "artifact_unavailable" unless record["content_ref"] == "run.artifacts/#{record['artifact_id']}.blob"
        raise Unavailable, "artifact_unavailable" unless record["content_bytes"] == bytes.bytesize
        raise Unavailable, "artifact_unavailable" unless record["content_sha256"] == Digest::SHA256.hexdigest(bytes)
      end

      def response(run, record, bytes)
        preview = ArtifactPreview.new(record.fetch("family"), parse(record, bytes))
        content = preview.content || raise(Unavailable, "artifact_large")
        raise Unavailable, "artifact_private" if content.empty?
        record.slice("run_id", "artifact_id", "family", "content_sha256", "content_bytes")
          .merge("schema_version" => 1, "content" => content, "limited" => preview.limited?(content), **ArtifactExtras.for(run, record, preview, self))
      end

      def parse(record, bytes)
        raise Unavailable, "artifact_unavailable" unless record["content_type"] == "application/json" && ArtifactPreview.supports?(record["family"])
        raise Unavailable, "artifact_unavailable" unless bytes.force_encoding(Encoding::UTF_8).valid_encoding?
        source = JSON.parse(bytes)
        raise Unavailable, "artifact_unavailable" unless source.is_a?(Hash) && !source.empty?
        reject_private!(source, bytes)
      end

      def reject_private!(source, bytes)
        if PrGraph::ContentScan::SECRET.match?(bytes) || PrGraph::ContentScan.violation(source, bytes)
          raise Unavailable, "artifact_private"
        end
        source
      end
    end
  end
end
