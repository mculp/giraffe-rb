# frozen_string_literal: true

require "digest"
require "json"
require_relative "preview"
require_relative "snapshot_drift"

module Giraffe
  module Project
    # Pins a canonical, fingerprinted project graph once onto a project run and verifies integrity on read.
    class PinnedSnapshot
      KEY = "project_snapshot"
      # Leaves >= 250 KiB headroom inside ContentScan::MAX_BYTES (1 MB) for config, children and runtime growth.
      MAX_GRAPH_BYTES = 750_000

      def self.fits?(graph) = JSON.generate(canonical(graph)).bytesize <= MAX_GRAPH_BYTES

      def self.canonical(graph)
        graph = graph.is_a?(Hash) ? graph : {}
        {"project" => graph["project"], "milestones" => sorted_milestones(graph),
         "issues" => rows(graph["issues"]).sort_by { |i| i["id"].to_s }, "blockers" => sorted_blockers(graph)}
      end

      def self.fingerprint(canonical) = Digest::SHA256.hexdigest(JSON.generate(canonical))

      def self.pin(run, graph:, expected_revision: nil)
        run.lock(expected_revision: expected_revision) { write_pin(run, graph: graph) }
      end

      def self.read(run)
        record = run.state[KEY]
        return nil unless record.is_a?(Hash)
        record.slice("graph", "fingerprint").merge("intact" => fingerprint(canonical(record["graph"])) == record["fingerprint"])
      end

      def self.drift(pinned_graph, current:)
        SnapshotDrift.new(pinned: canonical(pinned_graph), current: canonical(current)).to_h
      end

      def self.write_pin(run, graph:)
        raise Error, "only a project run pins a project snapshot" unless run.state["kind"] == "project"
        raise Error, "project snapshot is already pinned" if run.state[KEY]
        canonical = canonical(graph)
        raise Error, "project snapshot exceeds #{MAX_GRAPH_BYTES} bytes" if JSON.generate(canonical).bytesize > MAX_GRAPH_BYTES
        {"graph" => canonical, "fingerprint" => fingerprint(canonical)}.tap { |record| run.update(KEY => record) }
      end

      def self.rows(list) = Array(list).select { |row| row.is_a?(Hash) }

      def self.sorted_milestones(graph)
        rows(graph["milestones"]).map { |m| m.merge("issue_ids" => Array(m["issue_ids"]).sort) }.sort_by { |m| m["id"].to_s }
      end

      def self.sorted_blockers(graph)
        rows(graph["blockers"]).sort_by { |e| [e["blocker"].to_s, e["blocked"].to_s, e["required"].to_s] }
      end

      private_class_method :write_pin, :rows, :sorted_milestones, :sorted_blockers
    end
  end
end
