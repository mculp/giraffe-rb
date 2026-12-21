# frozen_string_literal: true

require_relative "bot_feedback_warnings"
require_relative "../cost_split"

module Giraffe
  class Observer
    class RunSnapshot
      QUESTION_FIELDS = %w[text role attempt_id id kind candidate_sha node_id diff_summary verification_sha256].freeze
      HIERARCHY_FIELDS = %w[kind parent_run_id project_mode child_launch_errors children needs_attention pinned_snapshot drift].freeze
      GRAPH_FIELDS = %w[run_id revision cursor graph_version candidate_sha status terminal nodes error pr_mismatch retries skips].freeze

      def initialize(run, catalog:)
        @run, @catalog = run, catalog
      end

      def snapshot(after:)
        view, checks = verified_view
        graph = graph_from(view, checks: checks)
        selected(graph).merge(bot_warnings(view)).merge(EventPage.new(view.fetch("state")).after(after))
                       .merge(details, "publication" => view["publication"]).merge(Observer::Completion.read(run))
      end

      private

      attr_reader :catalog, :run

      def graph_from(view, checks:)
        graph = GraphView.new(run, child_loader: ->(_parent, id) { open_child(id) }).snapshot(view)
        Evidence.new(run, state: view.fetch("state"), checks: checks).annotate(graph.fetch("nodes"))
        Diagnostics.new(run, state: view.fetch("state"), current_candidate: view.dig("projection", "current_candidate")).annotate(graph)
        graph
      end

      def bot_warnings(view)
        BotFeedbackWarnings.project(run, state: view.fetch("state"), current_candidate: view.dig("projection", "current_candidate"))
      end

      def open_child(id)
        return nil unless id
        catalog.open(id)
      rescue Error
        nil
      end

      def verified_view
        view = run.coordinator.recorded_view(verify_blobs: false)
        checks = ArtifactIntegrity.new(run).verify(view.dig("state", "artifacts"))
        [verified_publication(view, checks: checks), checks]
      end

      def verified_publication(view, checks:)
        return view unless view["publication"]
        candidate = view.dig("projection", "current_candidate")
        manifests = view.dig("state", "artifacts").select { |row| row["family"] == "publish_manifest" && row["status"] == "current" && row["candidate_sha"] == candidate }
        manifests.all? { |row| checks.dig(row["artifact_id"], "state") == "verified" } ? view : view.merge("publication" => nil)
      end

      def selected(graph)
        public = graph.slice(*GRAPH_FIELDS).merge(graph.slice(*HIERARCHY_FIELDS).compact)
        public.merge("storage" => StorageSummary.new(raw: graph["storage"], config: run.state["config"]).to_h,
                     "questions" => graph.fetch("questions").map { |question| question.slice(*QUESTION_FIELDS) }).merge(workflow_summary)
      end

      def workflow_summary
        workflow = run.workflow
        summary = {"steps" => workflow&.dig("steps") || Workflows::Contract.stages("PUBLISH"),
                   "workflow" => workflow&.slice(*Workflows::Projection::SUMMARY)&.reject { |key, value| key == "project_mode" && value.nil? }}
        return summary unless workflow
        summary.merge("workflow_revision_id" => run.workflow_revision_id, "workflow_revisions" => WorkflowRevisions.of(run))
      end

      def details
        cost = CostSplit.of(run)
        {"budget_usd" => run.state.dig("config", "run_budget_usd"), "charged_usd" => cost["total_usd"],
         "settled_usd" => cost["settled_usd"], "reserved_usd" => cost["reserved_usd"],
         "usage_by_role" => UsageSummary.new(run).by_role.then { |r| r unless r.empty? }, "created_at" => run.state["created_at"], "ticket" => ticket_summary,
         "cancel_requested" => run.cancel_requested?, "inspection" => inspection, "build_interruption" => InterruptionSummary.of(run), "worktree_summary" => WorktreeSummary.of(run)}.compact
      end

      def ticket_summary
        ticket = run.state["ticket"]
        summary = ticket.slice("id", "title")
        pr = ticket["pull_request"]
        return summary unless Workflows::AdoptPr.adopted?(run.workflow) && pr.is_a?(Hash)
        summary.merge("pull_request" => pr.slice("repository", "number", "base_sha", "head_sha"))
      end

      def inspection
        return unless Run.inspected?(run.path)
        repo = run.state.dig("config", "repo")
        {"read_only" => true,
         "repository" => repo.is_a?(String) && File.directory?(repo) ? "available" : "unavailable",
         "worktree" => File.directory?(File.join(run.directory, "worktree")) ? "available" : "unavailable"}
      end
    end
    private_constant :RunSnapshot
  end
end
