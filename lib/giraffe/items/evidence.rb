# frozen_string_literal: true

require "digest"
require "json"
require_relative "../observer/artifact"
require_relative "evidence_markdown"

module Giraffe
  module Items
    EvidenceBundle = Data.define(:candidate_sha, :artifact_digest, :artifacts, :evidence_key, :evidence_markdown, :evidence_files)
    EvidenceParts = Data.define(:node, :status, :sha, :digest, :artifacts)

    # Extracts verified candidate-bound artifacts, safe snapshot file paths, and deterministic evidence digests.
    class Evidence
      MAX_FILES = 6

      def initialize(run:, real_run_dir:, artifact_reader:)
        @run, @real_run_dir, @artifact_reader = run, real_run_dir, artifact_reader
      end

      def for(node, status:, question: nil)
        artifacts, previews = collect_artifacts(node)
        parts = evidence_parts(node, status: status, artifacts: artifacts, question: question)
        md = EvidenceMarkdown.new(run: run, node: node, question: question)
                             .render(artifacts: artifacts, previews: previews, candidate_sha: parts.sha, artifact_digest: parts.digest)
        build_bundle(parts, markdown: md)
      end

      private

      attr_reader :run, :real_run_dir, :artifact_reader

      def evidence_parts(node, status:, artifacts:, question:)
        EvidenceParts.new(node: node, status: status, sha: candidate_sha_for(node, artifacts: artifacts, question: question),
                          digest: primary_digest(node, artifacts: artifacts, question: question), artifacts: artifacts)
      end

      def build_bundle(parts, markdown:)
        files = parts.artifacts.filter_map { |row| row["snapshot_path"] }.uniq.first(MAX_FILES)
        EvidenceBundle.new(candidate_sha: parts.sha, artifact_digest: parts.digest, artifacts: parts.artifacts,
                           evidence_key: evidence_digest(parts, markdown: markdown), evidence_markdown: markdown, evidence_files: files)
      end

      def collect_artifacts(node)
        previews = []
        rows = Array(node["artifacts"]).map { |art| collect_one(art, previews: previews) }
        [rows, previews]
      end

      def collect_one(artifact, previews:)
        preview = read_preview(artifact)
        previews << preview if preview
        project_artifact(artifact, preview: preview)
      end

      def read_preview(artifact)
        return nil unless artifact.dig("integrity", "state") == "verified" && artifact["preview_available"]
        artifact_reader.read(run.fetch("run_id"), artifact_id: artifact.fetch("artifact_id"))
      rescue Observer::Artifact::Unavailable
        nil
      end

      def project_artifact(artifact, preview:)
        integrity = artifact.dig("integrity", "state").then { |s| s.nil? ? "missing" : s }
        {"artifact_id" => artifact["artifact_id"], "family" => artifact["family"], "attempt_id" => artifact["attempt_id"],
         "candidate_sha" => artifact["candidate_sha"], "content_sha256" => artifact["content_sha256"],
         "stale" => artifact["stale"] == true, "integrity" => integrity,
         "snapshot_path" => preview ? verified_blob_path(artifact["artifact_id"]) : nil}
      end

      def verified_blob_path(artifact_id)
        path = File.join(real_run_dir, "run.artifacts", "#{artifact_id}.blob")
        return nil if File.symlink?(path) || !File.file?(path)
        File.realpath(path)
      end

      def candidate_sha_for(node, artifacts:, question:)
        current = artifacts.reverse_each.find { |row| !row["stale"] && row["candidate_sha"] }
        last = artifacts.reverse_each.find { |row| row["candidate_sha"] }
        [question&.dig("candidate_sha"), node["candidate_sha"], current&.dig("candidate_sha"), last&.dig("candidate_sha")].compact.first
      end

      def primary_digest(node, artifacts:, question:)
        current = artifacts.reverse_each.find { |row| !row["stale"] && row["content_sha256"] }
        gate = Array(node["attempts"]).reverse_each.filter_map { |row| row.values_at("evidence_sha256", "outputs_sha256").compact.first }.first
        last = artifacts.reverse_each.find { |row| row["content_sha256"] }
        [question&.dig("verification_sha256"), current&.dig("content_sha256"), gate, last&.dig("content_sha256")].compact.first
      end

      def evidence_digest(parts, markdown:)
        prints = parts.artifacts.map { |a| a.values_at("artifact_id", "content_sha256", "stale", "integrity") }
        payload = [parts.node["id"], parts.status.status, parts.status.status_note, parts.status.cancel_reason,
                   parts.node["attempts"].size, parts.sha, parts.digest, prints, markdown]
        Digest::SHA256.hexdigest(JSON.generate(payload))
      end
    end
  end
end
