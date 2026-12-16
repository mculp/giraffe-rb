# frozen_string_literal: true

require_relative "../run_state"

module Giraffe
  module Workflows
    # Commits a validated proposal as a new workflow revision linked to its parent. Holds the
    # coordinator's admission lock (the one Coordinator#start holds across check_workflow! and
    # lease creation; never the harness lock), then the state journal's exclusive lock, so the
    # harness's own saves cannot interleave with the read and the append. A refusal appends
    # nothing. Retrying a request_id returns the original result and adds no second gate.
    # Intent: actor:, request_id:, node_type:, before:, expected_revision: (the workflow revision
    # id the caller looked at, never the journal revision).
    module Revision
      def self.confirm!(run, **intent)
        identity!(intent[:actor], intent[:request_id])
        run.coordinator.with_admission_lock { |graph| commit(run, graph, intent) }
      end

      def self.identity!(actor, request_id)
        raise Invalid, "Say who is making this change." unless present?(actor)
        raise Invalid, "A request ID is required." unless present?(request_id)
      end

      def self.present?(value) = value.is_a?(String) && !value.strip.empty?

      def self.commit(run, graph, intent)
        outcome = nil
        run.store.append_state_after_read { |rows| revise(run, graph, rows, intent).tap { |pair| outcome = pair.last }.first }
        outcome
      end

      # Returns [row to append or nil, result].
      def self.revise(run, graph, rows, intent)
        chain = RunState.workflow_chain(rows)
        prior = chain.find { |r| r["revision"] && r["revision"]["request_id"] == intent[:request_id] }
        return [nil, replay(prior, intent)] if prior
        seal(rows, chain.last, draft(Edit.view(run, graph, rows, chain), intent), intent)
      end

      def self.draft(view, intent)
        Edit.propose(view, intent[:node_type] || Edit::DEFAULT_TYPE, before: intent[:before] || Edit::PUBLISH,
                     expected_revision: intent[:expected_revision])
      end

      def self.seal(rows, parent, proposal, intent)
        row = next_row(rows, parent, proposal, intent)
        RunState.latest(rows + [row], row["run_id"]) # must still replay; otherwise nothing is written
        [row, accepted(row["workflow_revision"], proposal["snapshot"], path: proposal["path"])]
      end

      def self.next_row(rows, parent, proposal, intent)
        latest = RunState.latest(rows)
        marker = marker(parent, proposal, intent, latest["run_id"])
        latest.merge("revision" => latest["revision"] + 1, "workflow_revision" => marker,
                     "config" => latest["config"].merge("workflow_snapshot" => proposal["snapshot"]))
      end

      def self.marker(parent, proposal, intent, run_id)
        {"id" => parent["id"] + 1, "parent_revision_id" => parent["id"], "actor" => intent[:actor],
         "request_id" => intent[:request_id], "insertion_point" => proposal["insertion_point"], "run_id" => run_id}
      end

      def self.replay(prior, intent)
        point = prior["revision"]["insertion_point"]
        added = point && prior["snapshot"]["nodes"].find { |n| n["id"] == point["node_id"] }
        same = added && added["kind"] == (intent[:node_type] || Edit::DEFAULT_TYPE) && point["before"] == (intent[:before] || Edit::PUBLISH)
        raise Invalid, "This request ID was already used for a different change." unless same
        accepted(prior["revision"], prior["snapshot"], replayed: true)
      end

      def self.accepted(marker, snapshot, replayed: false, path: nil)
        added = snapshot["nodes"].find { |n| n["id"] == marker["insertion_point"]["node_id"] }
        {"status" => "accepted", "enforced" => true, "replayed" => replayed, "revision" => marker["id"],
         "request_id" => marker["request_id"], "insertion_point" => marker["insertion_point"],
         "path" => path || before_path(snapshot, added)}
      end

      def self.before_path(snapshot, added)
        Edit.path(snapshot.merge("nodes" => snapshot["nodes"] - [added], "steps" => snapshot["steps"] - [added["id"]]), added)
      end
    end
  end
end
