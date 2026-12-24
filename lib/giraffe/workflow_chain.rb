# frozen_string_literal: true

require_relative "errors"
require_relative "workflows/contract"
require_relative "workflows/graph"

module Giraffe
  # A pre-workflow journal has no pin anywhere. Revision 1 is the pinned
  # snapshot; each later one is a linked insertion or promotion edit of its parent.
  # Rows that carry no "workflow_revision" repeat the revision in force.
  module WorkflowChain
    # "origins" is derived from nodes, steps and dependencies, so it moves with an edit.
    SNAPSHOT_EDITABLE = %w[digest base_digest nodes node_types steps dependencies origins].freeze
    SNAPSHOT_PROMOTABLE = %w[digest base_digest finish steps dependencies origins].freeze
    REVISION_FIELDS = %w[id parent_revision_id actor request_id insertion_point run_id].freeze
    PROMOTION_FIELDS = %w[id parent_revision_id actor request_id promotion run_id].freeze
    PROMOTION = {"from" => "PUBLISH", "to" => "DONE"}.freeze

    # Returns the accepted revisions in order as {"id", "snapshot", "revision"}.
    def self.build(rows)
      rows.each_with_object([]) { |row, chain| extend_chain(chain, row: row) }
    end

    def self.extend_chain(chain, row:)
      marker = row["workflow_revision"]
      return chain << first_revision(row, marker: marker) if chain.empty?
      return chain << next_revision!(chain, marker: marker, row: row) if marker && marker["id"] != chain.last["id"]
      repeat!(chain.last, marker: marker, snapshot: row.dig("config", "workflow_snapshot"))
    end

    def self.first_revision(row, marker:)
      raise Error, "workflow revision 1 cannot name a parent" if marker && marker["parent_revision_id"]
      {"id" => 1, "snapshot" => row.dig("config", "workflow_snapshot"), "revision" => nil}
    end

    def self.repeat!(current, marker:, snapshot:)
      raise Error, "workflow changed between revisions" unless snapshot == current["snapshot"]
      raise Error, "workflow revision record changed" if marker && marker != current["revision"]
    end

    def self.next_revision!(chain, marker:, row:)
      snapshot = row.dig("config", "workflow_snapshot")
      kind = check_marker!(chain.last, marker: marker, row: row)
      verify_change!(kind, chain: chain, marker: marker, snapshot: snapshot)
      {"id" => marker["id"], "snapshot" => snapshot, "revision" => marker}
    end

    def self.check_marker!(parent, marker:, row:)
      kind = marker_kind!(marker)
      raise Error, "workflow revision gap or fork" unless marker["id"] == parent["id"] + 1 && marker["parent_revision_id"] == parent["id"]
      raise Error, "workflow revision belongs to another run" unless marker["run_id"] == row["run_id"]
      raise Error, "workflow revision needs an actor and request" unless %w[actor request_id].all? { |k| marker[k].is_a?(String) && !marker[k].empty? }
      kind
    end

    def self.marker_kind!(marker)
      raise Error, "invalid workflow revision record" unless marker.is_a?(Hash)
      return :insertion if marker.keys.sort == REVISION_FIELDS.sort
      return :promotion if marker.keys.sort == PROMOTION_FIELDS.sort
      raise Error, "invalid workflow revision record"
    end

    def self.verify_change!(kind, chain:, marker:, snapshot:)
      parent, root = chain.last["snapshot"], chain.first["snapshot"]
      return verify_insertion!(parent, child: snapshot, point: marker["insertion_point"], root: root) if kind == :insertion
      verify_promotion!(parent, child: snapshot, promotion: marker["promotion"], root: root)
    end

    def self.verify_promotion!(parent, child:, promotion:, root:)
      raise Error, "workflow revision needs a pinned snapshot" unless [parent, child, root].all?(Hash)
      raise Error, "workflow promotion must advance Publish to Done" unless promotion == PROMOTION && parent["finish"] == "PUBLISH" && child["finish"] == "DONE"
      raise Error, "workflow promotion changed more than its stopping point" unless parent.except(*SNAPSHOT_PROMOTABLE) == child.except(*SNAPSHOT_PROMOTABLE)
      raise Error, "workflow revision changed its base" unless child["base_digest"] == root.values_at("base_digest", "digest").compact.first
      verify_promoted_graph!(parent, child: child)
    end

    def self.verify_promoted_graph!(parent, child:)
      raise Error, "workflow promotion requires a delivery-compatible contract" unless Workflows::Contract.compatible?(child)
      expected = Workflows::Graph.new(parent.merge("finish" => "DONE"))
      raise Error, "workflow promotion rewrote earlier steps" unless child["steps"] == expected.steps && expected.steps.first(parent["steps"].size) == parent["steps"]
      raise Error, "workflow promotion rewrote dependencies" unless child["dependencies"] == expected.dependencies
      raise Error, "workflow promotion digest mismatch" unless child["digest"] == Workflows::Contract.digest(child.except("digest"))
    end

    def self.verify_insertion!(parent, child:, point:, root:)
      raise Error, "workflow revision needs a pinned snapshot" unless [parent, child, root].all?(Hash)
      raise Error, "workflow revision needs an insertion point" unless point.is_a?(Hash) && point["before"].is_a?(String)
      raise Error, "workflow revision changed more than an insertion" unless parent.except(*SNAPSHOT_EDITABLE) == child.except(*SNAPSHOT_EDITABLE)
      raise Error, "workflow revision changed its base" unless child["base_digest"] == root.values_at("base_digest", "digest").compact.first
      verify_node!(parent, child: child, point: point, node: added_node!(parent, child: child))
    end

    def self.added_node!(parent, child:)
      added = child.fetch("nodes", []) - parent.fetch("nodes", [])
      raise Error, "workflow revision must insert exactly one node" unless added.one? && child["nodes"].size == parent["nodes"].size + 1
      raise Error, "workflow revision rewrote earlier nodes" unless child["nodes"] - added == parent["nodes"]
      added.first
    end

    def self.verify_node!(parent, child:, point:, node:)
      raise Error, "workflow revision insertion point mismatch" unless node["before"] == point["before"] && node["id"] == point["node_id"]
      raise Error, "workflow revision placed a node where it cannot go" unless placeable?(node)
      raise Error, "workflow revision changed its node types" unless child["node_types"] == (parent.key?("node_types") ? Workflows::NodeTypes.versions(child["nodes"]) : nil)
      verify_steps!(parent, child: child, node: node)
    end

    def self.placeable?(node)
      kind = node["kind"]
      Workflows::NodeTypes.known?(kind) && Workflows::NodeTypes.fetch(kind).placement.include?(node["before"])
    end

    def self.verify_steps!(parent, child:, node:)
      id = node["id"]
      steps = child["steps"]
      raise Error, "workflow revision rewrote earlier steps" unless steps.is_a?(Array) && steps.count(id) == 1 && steps - [id] == parent["steps"]
      raise Error, "workflow revision placed a step out of order" unless steps.index(id) < steps.index(node["before"].to_s) || !steps.include?(node["before"])
      raise Error, "workflow revision rewrote dependencies" unless expected_dependencies(parent, node: node) == child["dependencies"]
    end

    # Only the new node and the stage it guards may differ from the parent's wiring.
    def self.expected_dependencies(parent, node:)
      deps, stage = parent["dependencies"], node["before"]
      return unless deps.is_a?(Hash)
      inputs = node["after"].empty? ? Workflows::Contract::DEPENDENCIES[stage] : node["after"]
      guarded = parent["nodes"].none? { |n| n["before"] == stage } ? [node["id"]] : (deps[stage] + [node["id"]]) - node["after"]
      deps.merge(node["id"] => inputs, stage => guarded)
    end
  end
end
