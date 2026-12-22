# frozen_string_literal: true

module Giraffe
  class Observer
    class Evidence
      def initialize(run, state:, checks:)
        @run, @state, @checks = run, state, checks
        @sources = state["artifacts"].to_h { |item| [item["artifact_id"], item["attempt_id"]] }
      end

      def annotate(nodes)
        nodes.each { |node| link_node(node) }
      end

      private

      attr_reader :run, :state, :checks, :sources

      def link_node(node)
        node["artifacts"].each { |item| annotate_artifact(item) }
        node["attempts"].each { |row| row["result"] ||= state.dig("manifests", row["attempt_id"], "result", "state") }
      end

      # Tool results arrive with their own verdict; only journal artifacts are checked here.
      def annotate_artifact(item)
        return if item.key?("integrity")
        attempt_id = sources[item["artifact_id"]]
        item["attempt_id"] = attempt_id
        item["integrity"] = checks.fetch(item["artifact_id"]) { ArtifactIntegrity.new(run).missing(attempt_id) }
        item["preview_available"] = item.dig("integrity", "state") == "verified" && ArtifactPreview.supports?(item["family"])
      end
    end
    private_constant :Evidence
  end
end
