# frozen_string_literal: true

require_relative "catalog"
require_relative "graph"
require_relative "../run_state"
require_relative "revision"

module Giraffe
  module Workflows
    # Editing of one run's pinned workflow. A proposal is a dry run and is never
    # enforced; only +confirm!+ commits a linked revision. The catalog and the
    # validator live in Catalog, shared by every editing surface.
    module Edit
      include Catalog
      extend Catalog

      NODE_ID = "w-human-approval-before-publish"

      def self.node(kind, before:)
        {"id" => NODE_ID, "kind" => kind, "name" => NodeTypes.fetch(kind).label, "before" => before, "after" => [],
         "prompt" => "Approve the verified candidate before it is published?"}
      end

      # Pure dry run: validates, then returns the would-be snapshot and path.
      def self.propose(run, node_type: DEFAULT_TYPE, before: PUBLISH, expected_revision: nil)
        validate!(run, kind: node_type, before: before, expected_revision: expected_revision)
        proposal(run, added: node(node_type, before: before))
      end

      def self.proposal(run, added:)
        snapshot = run.fetch("snapshot")
        {"status" => "proposed", "enforced" => false, "node_type" => added["kind"], "before" => added["before"],
         "insertion_point" => {"before" => added["before"], "node_id" => added["id"]},
         "expected_revision" => revision(run), "path" => path(snapshot, added: added), "snapshot" => grow(snapshot, added: added)}
      end

      def self.grow(snapshot, added:)
        base = snapshot.values_at("base_digest", "digest").compact.first
        form = snapshot.except("digest", "steps", "dependencies").merge("nodes" => snapshot["nodes"] + [added], "base_digest" => base)
        graph = Graph.new(form)
        plan = form.merge("steps" => graph.steps, "dependencies" => graph.dependencies, **pinned_types(form))
        plan.merge("digest" => Contract.digest(plan))
      end

      # A plan pinned before node types had versions keeps the rules it was pinned under.
      def self.pinned_types(form)
        form.key?("node_types") ? {"node_types" => NodeTypes.versions(form["nodes"])} : {}
      end
      private_class_method :pinned_types

      def self.path(snapshot, added:)
        steps = snapshot["steps"]
        index = steps.index(added["before"])
        (steps.take(index) + [added["id"]] + steps.drop(index)).filter_map { |id| step_label(snapshot, added: added, id: id) }
      end

      def self.step_label(snapshot, added:, id:)
        return added["name"] if id == added["id"]
        return label(id) if Contract::STAGES.include?(id)
        snapshot["nodes"].find { |n| n["id"] == id }&.fetch("name")
      end

      def self.display_path(proposal) = proposal.fetch("path").join(" → ")

      # Commits a proposal as a linked revision; see Revision.
      def self.confirm!(run, **intent) = Revision.confirm!(run, **intent)

      # The run as the validator sees it, read under the same lock confirm! holds.
      def self.live_view(run)
        run.coordinator.with_admission_lock do |graph|
          rows = run.store.read_states
          view(run, graph: graph, rows: rows, chain: RunState.workflow_chain(rows))
        end
      end

      def self.view(run, graph:, rows:, chain:)
        {"status" => RunState.latest(rows, id: run.store.run_id)["status"], "snapshot" => chain.last["snapshot"],
         "revision" => chain.last["id"], "attempts" => graph["attempts"], "events" => graph["events"]}
      end

      def self.propose_from_text(run, text:, expected_revision: nil)
        payload = parse(text)
        propose(run, node_type: payload["node_type"], before: payload["before"], expected_revision: expected_revision)
      end
    end
  end
end
