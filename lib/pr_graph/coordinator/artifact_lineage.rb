# frozen_string_literal: true

module PrGraph
  class Coordinator
    class ArtifactLineage
      include Component

      def artifact_link(relation, source:, target:, reason:)
        {"e" => "link", "link_id" => SecureRandom.uuid, "relation" => relation, "from_artifact_id" => source,
         "to_artifact_id" => target, "reason" => reason}
      end

      def artifact_lifecycle_payloads(node, outputs:, state:, candidate:)
        current = state.fetch("artifacts").select { |target| target["status"] == "current" }
        superseded = supersessions(outputs, targets: other_outputs(current, outputs: outputs), node: node)
        return superseded unless node == runtime.lineage_contract.trigger_node

        superseded + invalidations(outputs, targets: remaining(current, superseded: superseded), candidate: candidate)
      end

      private

      def other_outputs(targets, outputs:)
        ids = outputs.map { |artifact| artifact["artifact_id"] }
        targets.reject { |target| ids.include?(target["artifact_id"]) }
      end

      def supersessions(outputs, targets:, node:)
        outputs.flat_map do |source|
          matches = targets.select { |target| target["family"] == source["family"] && target["node"] == source["node"] }
          matches.map { |target| link("supersedes", source: source, target: target, reason: "new #{node} attempt output") }
        end
      end

      def remaining(targets, superseded:)
        ids = superseded.map { |link| link["to_artifact_id"] }
        targets.reject { |target| ids.include?(target["artifact_id"]) }
      end

      def invalidations(outputs, targets:, candidate:)
        build_review = outputs.find { |artifact| artifact["family"] == "self_review" }
        targets.filter_map { |target| invalidation(target, build_review: build_review, outputs: outputs, candidate: candidate) }
      end

      def invalidation(target, build_review:, outputs:, candidate:)
        return unless runtime.lineage_contract.candidate_dependent?(target["family"])
        return link("invalidates", source: build_review, target: target, reason: "BUILD supplies current review evidence") if replaced_review?(target, build_review: build_review)
        reason = build_reason(target, candidate: candidate)
        reason && link("invalidates", source: build_source(outputs), target: target, reason: reason)
      end

      def build_source(outputs)
        runtime.artifact_index.output_by_family!(outputs, family: runtime.lineage_contract.source_family)
      end

      def build_reason(target, candidate:)
        return "BUILD changed candidate SHA" unless target["candidate_sha"] == candidate

        "BUILD completed a new attempt" if runtime.run_policy.added_node_policy(target["node"])
      end

      def replaced_review?(target, build_review:)
        build_review && target["family"] == "self_review" && target["node"] == "SELF-REVIEW"
      end

      def link(relation, source:, target:, reason:)
        artifact_link(relation, source: source["artifact_id"], target: target["artifact_id"], reason: reason)
      end
    end
  end
end
