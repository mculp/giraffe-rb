# frozen_string_literal: true

require "digest"
require "json"
require_relative "run"
require_relative "node_view"
require_relative "attempt_provenance"
require_relative "requirements"
require_relative "graph_rollup"
require_relative "run_history"
require_relative "skipped_gate"
require_relative "not_applicable_step"
require_relative "workflows/projection"
require_relative "workflows/contract"

module Giraffe
  # Public read model for a future HTTP/SSE frontend. The graph definition is separate from run
  # progress and from the append-only evidence; clients never need paths to private prompt files.
  class GraphView
    def initialize(run, child_snapshot: nil, current_project: nil, child_loader: nil)
      @run, @current_project, @child_loader = run, current_project, child_loader
      @child_snapshot = child_snapshot || ->(child) { GraphView.new(child).snapshot(rollup: false) }
    end

    def snapshot(view = run.coordinator.read_view, rollup: true)
      own = build_own(view)
      return own unless rollup && GraphRollup.applies?(run)
      own.merge(GraphRollup.new(run: run, own_snapshot: own, snapshotter: child_snapshot, options: {child_loader: child_loader, current_project: current_project}).call)
    end

    def events(after: 0)
      raise Error, "event cursor must be a nonnegative integer" unless after.is_a?(Integer) && after >= 0
      events = run.coordinator.snapshot.fetch("events")
      raise Error, "event cursor is ahead of the run" if after > events.length
      stamp.merge("after" => after, "cursor" => events.length, "events" => events.drop(after))
    end

    private

    attr_reader :run, :current_project, :child_loader, :child_snapshot

    def build_own(view)
      definition = definition_of(run.graph, policy: run.coordinator.policy)
      graph = Workflows::Projection.new(run: run, view: view).apply(position(view, definition: definition).merge(projected(view, definition: definition)).merge(controls))
      confirmed = confirm_publication(graph, publication: view["publication"]).merge("pr_mismatch" => latest_mismatch(graph["candidate_sha"]))
      confirmed.merge("nodes" => scoped_nodes(confirmed.fetch("nodes"), artifacts: view.dig("state", "artifacts")))
               .merge(run.state.slice("kind", "parent_run_id").compact).merge(RunHistory.of(run, candidate: confirmed["candidate_sha"]))
    end

    def scoped_nodes(rows, artifacts:)
      scope = NodeScope.new(run)
      rows.map { |row| NotApplicableStep.mark(run, row: scope.apply(annotate_attempts(row)), artifacts: artifacts) }
    end

    # An attempt can have closed even if the event and the current candidate
    # disagree. Keep that history, but never award Publish on a status alone.
    def confirm_publication(graph, publication:)
      completed = graph.fetch("nodes").find { |row| row["id"] == "PUBLISH" && row["status"] == "completed" }
      return graph if completed && (publication || pending_republication?(graph, node: completed))
      return graph unless completed || graph["status"] == "draft_pr"
      completed["status"] = "unconfirmed" if completed
      graph.merge("status" => "unconfirmed", "commands" => [])
    end

    def pending_republication?(graph, node:)
      return false if graph["status"] == "draft_pr" || !graph["candidate_sha"]
      manifests = node["artifacts"].select { |artifact| artifact["family"] == "publish_manifest" }
      return false if manifests.empty? || manifests.any? { |artifact| artifact["candidate_sha"] == graph["candidate_sha"] }
      node.merge!("status" => "blocked", "blocked_reasons" => ["waiting to publish the repaired candidate"])
    end

    # The details of a pull request that was not the one and the head the run expected, recorded before the step that
    # found it stopped. Nil when there is none.
    def latest_mismatch(candidate)
      records = run.state.fetch("runtime", {}).fetch("mismatches", {}).select { |_node, held| held["candidate_sha"] == candidate }
      node, record = records.to_a.last
      node && record.merge("node" => node, "expected_sha" => record["candidate_sha"])
    end

    # Every answer says which run it describes, and at which revision of the run's metadata.
    def stamp = {"schema_version" => 1, "run_id" => run.id, "revision" => run.state["revision"]}

    def definition_of(graph, policy:)
      {"nodes" => policy.fetch("nodes"), "dependencies" => graph.fetch("dependencies"), "legal_edges" => graph.fetch("legal_edges")}
    end

    # Where the run stands in its execution events, and the graph it follows. A client sees the graph change when its version does.
    def position(view, definition:)
      stamp.merge("cursor" => view["state"]["events"].length, "status" => run.state["status"],
                  "graph_version" => Digest::SHA256.hexdigest(JSON.generate(definition)), "definition" => definition)
    end

    # What the coordinator works out from the evidence: the candidate, whether the run is over, and where each node stands.
    def projected(view, definition:)
      projection = view["projection"]
      {"candidate_sha" => projection["current_candidate"], "terminal" => projection["terminal"],
       "nodes" => nodes(view, definition: definition), "validation_error" => projection["validation_error"]}
    end

    # What waits on a person, and what a person can do about it.
    def controls
      storage = run.store.sync_status
      commands = storage["mode"] == "local" ? %w[answer resume cancel] : %w[answer resume cancel sync]
      {"questions" => run.state["questions"], "error" => run.state["error"], "storage" => storage,
       "commands" => commands, "graph_editing" => false}
    end

    def annotate_attempts(row) = Requirements.expose(run, row: AttemptProvenance.expose(run, row: row))

    def nodes(view, definition:)
      progress = NodeView::Progress.new(run_status: run.state["status"], questions: run.state["questions"], state: view["state"], projection: view["projection"])
      rows = definition["nodes"].map { |name, rules| NodeView.new(name, rules: rules, dependencies: definition["dependencies"].fetch(name), progress: progress).to_h }
      rows.map { |row| SkippedGate.mark(run, row: row, candidate: view["projection"]["current_candidate"]) }
    end

    class NodeScope
      def initialize(run)
        @run = run
      end

      RUNNING = %w[active waiting_for_answers paused cancelled].freeze
      RETIRED_REASON = "retired legacy node; BUILD's own self_review output is the review evidence"

      def apply(row)
        state, reason = scope_of(row)
        row = row.merge("run_state" => state, "reason" => reason)
        row = row.merge("retired" => true) if retired?(row)
        row["id"] == "BUILD" ? row.merge("review_evidence" => row["artifacts"].select { |a| a["family"] == "self_review" }) : row
      end

      private

      attr_reader :run

      def retired?(row) = row["id"] == "SELF-REVIEW" || (row["status"] == "retired")

      def scope_of(row)
        return [nil, RETIRED_REASON] if retired?(row) && row["attempts"].empty?
        return ["running", "attempt in progress"] if RUNNING.include?(row["status"])
        return ["failed", "pull request publication could not be confirmed"] if row["status"] == "unconfirmed"
        started_scope(row) || unstarted(row)
      end

      def started_scope(row)
        return ["skipped", row.dig("skip", "reason")] if row["status"] == "skipped"
        return ["completed", "result recorded"] if row["status"] == "completed"
        ["failed", row.dig("attempts", -1, "reason") || "attempt failed"] if row["status"] == "failed"
      end

      def unstarted(row)
        finish = run.workflow&.fetch("finish", nil) || "PUBLISH"
        return out_of_scope(row, finish: finish) if outside?(row, finish: finish)
        return ["pending", "ready for the runner"] if row["status"] == "runnable"
        ["pending", pending_reason(row)]
      end

      def pending_reason(row)
        row["blocked_reasons"].first || "waiting for #{Array(row['dependencies']).join(' + ')}"
      end

      def out_of_scope(row, finish:)
        return ["out_of_scope", "#{row['id']} is not scheduled by this workflow"] unless Workflows::Contract::STAGES.include?(row["id"])
        return ["out_of_scope", "#{row['id']} was removed from this workflow"] if removed?(row, finish: finish)
        ["out_of_scope", "finish at #{finish == 'PUBLISH' ? 'draft' : finish.downcase}: this run ends before #{row['id']}"]
      end

      def outside?(row, finish:)
        !row["kind"] && (!Workflows::Contract.stages(finish).include?(row["id"]) || removed?(row, finish: finish))
      end

      def removed?(row, finish:)
        Workflows::Contract.stages(finish).include?(row["id"]) && Array(run.workflow&.dig("removed")).include?(row["id"])
      end
    end
    private_constant :NodeScope
  end
end
