# frozen_string_literal: true

require_relative "contract"
require_relative "graph"
require_relative "settings"
require_relative "validation"
require_relative "../run_state"

module Giraffe
  module Workflows
    # Promotes a finished draft-PR run (finish: "PUBLISH") into the post-publication delivery graph
    # (finish: "DONE") by appending one validated workflow revision and pausing the run so the
    # harness resumes directly at CI-WATCH..DONE on the existing graph and pull request.
    module Promotion
      FROM = "PUBLISH"
      TO = "DONE"
      PROMOTION = {"from" => FROM, "to" => TO}.freeze

      def self.eligible?(run, view: nil) = refusal(run, view: view).nil?

      def self.available?(run, snapshot:)
        return false if run_reason(run) || snapshot_reason(run.workflow, status: run.state["status"])
        !snapshot["terminal"] && !snapshot["publication"].nil? &&
          snapshot.fetch("nodes").any? { |n| n["id"] == FROM && n["status"] == "completed" }
      end

      def self.refusal(run, view: nil)
        run_reason(run) || snapshot_reason(run.workflow, status: run.state["status"]) || publication_reason(view || run.coordinator.recorded_view)
      end

      def self.validate!(run, view: nil)
        reason = refusal(run, view: view)
        raise Invalid, reason if reason
        true
      end

      def self.grow(snapshot)
        base = snapshot.values_at("base_digest", "digest").compact.first
        form = snapshot.except("digest", "steps", "dependencies").merge("finish" => TO, "base_digest" => base).tap { |f| f["removed"] -= [TO] if f["removed"] }
        graph = Graph.new(form)
        plan = form.merge("steps" => graph.steps, "dependencies" => graph.dependencies)
        plan.merge("digest" => Contract.digest(plan))
      end

      def self.promote!(run, actor:, request_id:)
        identity!(actor: actor, request_id: request_id)
        view = run.coordinator.recorded_view
        outcome = commit(run, view: view, intent: {actor: actor, request_id: request_id})
        run.reload!
        outcome
      end

      def self.commit(run, view:, intent:)
        outcome = nil
        run.store.append_state_after_read { |rows| revise(run, view: view, rows: rows, intent: intent).tap { |pair| outcome = pair.last }.first }
        outcome
      end

      def self.identity!(actor:, request_id:)
        raise Invalid, "Say who is making this change." unless present?(actor)
        raise Invalid, "A request ID is required." unless present?(request_id)
      end

      def self.present?(value) = value.is_a?(String) && !value.strip.empty?

      def self.run_reason(run, state: run.state)
        return "Project runs cannot be promoted to Done." if state["kind"] == "project"
        return "Restored runs are read-only and cannot be promoted." if Run.inspected?(run.path)
        "Cancelled runs cannot be promoted." if state["status"] == "cancelled" || run.cancel_requested?
      end

      def self.snapshot_reason(snapshot, status:)
        return "This run has no pinned workflow to promote." unless snapshot.is_a?(Hash)
        return "This run already continues to Done." if snapshot["finish"] == TO
        return "Only finished Draft PR runs can be promoted to Done." unless snapshot["finish"] == FROM
        return "Wait until the draft PR finishes before continuing to Done." unless status == "draft_pr"
        "This workflow contract predates post-publication delivery and cannot be promoted." unless Contract.compatible?(snapshot.merge("finish" => TO))
      end

      def self.publication_reason(view)
        return "This run has already finished." if view.dig("projection", "terminal")
        "No confirmed draft PR was recorded for this commit." unless view["publication"]
      end

      def self.revise(run, view:, rows:, intent:)
        chain = RunState.workflow_chain(rows)
        prior = chain.find { |r| r["revision"] && r["revision"]["request_id"] == intent[:request_id] }
        return [nil, replay(prior)] if prior
        seal(run, view: view, rows: rows, intent: intent)
      end

      def self.seal(run, view:, rows:, intent:)
        latest = RunState.latest(rows, id: run.store.run_id)
        validate_latest!(run, latest: latest, view: view)
        row = build_row(latest, parent: RunState.workflow_chain(rows).last, intent: intent)
        RunState.latest(rows + [row], id: row["run_id"])
        [row, accepted(row["workflow_revision"], snapshot: row.dig("config", "workflow_snapshot"))]
      end

      def self.validate_latest!(run, latest:, view:)
        reason = run_reason(run, state: latest) || snapshot_reason(latest.dig("config", "workflow_snapshot"), status: latest["status"]) || publication_reason(view)
        raise Invalid, reason if reason
      end

      def self.build_row(latest, parent:, intent:)
        promoted = verified_snapshot(latest)
        marker = marker(parent, intent: intent, run_id: latest["run_id"])
        latest.merge("revision" => latest["revision"] + 1, "status" => "paused", "error" => nil,
                     "workflow_revision" => marker, "config" => latest["config"].merge("workflow_snapshot" => promoted))
      end

      def self.verified_snapshot(latest)
        config = latest.fetch("config")
        promoted = grow(config.fetch("workflow_snapshot"))
        Settings.verify!(promoted, config: config)
        Validation.new(config).plan!(promoted)
        promoted
      end

      def self.marker(parent, intent:, run_id:)
        {"id" => parent["id"] + 1, "parent_revision_id" => parent["id"], "actor" => intent[:actor],
         "request_id" => intent[:request_id], "promotion" => PROMOTION, "run_id" => run_id}
      end

      def self.replay(prior)
        raise Invalid, "This request ID was already used for a different change." unless prior.dig("revision", "promotion") == PROMOTION
        accepted(prior["revision"], snapshot: prior["snapshot"], replayed: true)
      end

      def self.accepted(marker, snapshot:, replayed: false)
        {"status" => "accepted", "enforced" => true, "replayed" => replayed, "revision" => marker["id"],
         "request_id" => marker["request_id"], "promotion" => marker["promotion"], "finish" => snapshot["finish"],
         "steps" => snapshot["steps"]}
      end
    end
  end
end
