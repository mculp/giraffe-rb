# frozen_string_literal: true

require_relative "observer/catalog"
require_relative "observer/artifact"
require_relative "observer/completion"
require_relative "artifact_integrity"
require_relative "storage_summary"
require_relative "graph_view"
require_relative "call_ledger"
require_relative "harness"

module Giraffe
  # Polling returns metadata only. An explicit request to Observer::Artifact
  # reads a selected record without loading its backend.
  class Observer
    EVENT_FIELDS = %w[seq ts e node phase iteration kind pass n from to pr candidate_sha attempt_id].freeze
    QUESTION_FIELDS = %w[text role attempt_id id kind candidate_sha node_id diff_summary verification_sha256].freeze
    PAGE = 100

    def initialize(directory)
      @directory = directory
    end

    def read(id = nil, after: nil, &decorate)
      catalog = Catalog.new(@directory)
      result = {"schema_version" => 1, "runs" => catalog.rows, "skipped" => catalog.skipped}
      result["run"] = details_for(catalog, id, after, &decorate) if id
      result
    end

    private

    def details_for(catalog, id, after)
      @catalog, @run = catalog, catalog.open(id)
      data = snapshot(after)
      catalog.rows.find { |row| row["run_id"] == id }.merge!(data.slice("status", "revision"))
      yield(@run, data) if block_given?
      data
    end

    def snapshot(after)
      view, checks = verified_view
      graph = GraphView.new(@run, child_loader: method(:open_child)).snapshot(view)
      link_attempts(graph.fetch("nodes"), view.fetch("state"), checks)
      selected(graph).merge(activity(view["state"].fetch("events"), after)).merge(details, "publication" => view["publication"]).merge(Observer::Completion.read(@run))
    end

    def open_child(_parent, id)
      return nil unless id
      @catalog.open(id)
    rescue Error
      nil
    end

    def verified_view
      view = @run.coordinator.recorded_view(verify_blobs: false)
      checks = ArtifactIntegrity.new(@run).verify(view.dig("state", "artifacts"))
      [verified_publication(view, checks), checks]
    end

    def verified_publication(view, checks)
      return view unless view["publication"]
      candidate = view.dig("projection", "current_candidate")
      manifests = view.dig("state", "artifacts").select { |row| row["family"] == "publish_manifest" && row["status"] == "current" && row["candidate_sha"] == candidate }
      manifests.all? { |row| checks.dig(row["artifact_id"], "state") == "verified" } ? view : view.merge("publication" => nil)
    end

    # Keep the shared graph API stable. Inspector rows also identify the attempt
    # that produced each artifact, per-artifact integrity, and earlier closed attempts.
    def link_attempts(nodes, state, checks)
      sources = state["artifacts"].to_h { |item| [item["artifact_id"], item["attempt_id"]] }
      nodes.each { |node| link_node(node, state, sources, checks) }
    end

    def link_node(node, state, sources, checks)
      node["artifacts"].each { |item| annotate_artifact(item, sources, checks) }
      node["attempts"].each { |row| row["result"] ||= state.dig("manifests", row["attempt_id"], "result", "state") }
    end

    def annotate_artifact(item, sources, checks)
      attempt_id = sources[item["artifact_id"]]
      item["attempt_id"] = attempt_id
      item["integrity"] = checks.fetch(item["artifact_id"]) { ArtifactIntegrity.new(@run).missing(attempt_id) }
      item["preview_available"] = item.dig("integrity", "state") == "verified" && ArtifactPreview.supports?(item["family"])
    end

    HIERARCHY_FIELDS = %w[kind parent_run_id children needs_attention pinned_snapshot drift].freeze

    def selected(graph)
      public = graph.slice("run_id", "revision", "cursor", "graph_version", "candidate_sha", "status", "terminal", "nodes", "error", "pr_mismatch")
      extra = graph.slice(*HIERARCHY_FIELDS).compact
      base = public.merge(extra, "storage" => StorageSummary.new(graph["storage"], @run.state["config"]).to_h, "steps" => @run.workflow&.dig("steps") || Workflows::Contract.stages("PUBLISH"),
                          "workflow" => @run.workflow&.slice(*Workflows::Projection::SUMMARY), "questions" => graph["questions"].map { |q| q.slice(*QUESTION_FIELDS) })
      @run.workflow ? base.merge("workflow_revision_id" => @run.workflow_revision_id) : base
    end

    def details
      ledger = CallLedger.new(@run)
      reserved = ledger.entries.values.select { |call| call["state"] == "started" }.sum { |call| call["charge"] }
      {"budget_usd" => @run.state.dig("config", "run_budget_usd"), "charged_usd" => ledger.spent, "reserved_usd" => reserved, "created_at" => @run.state["created_at"], "ticket" => ticket_summary, "cancel_requested" => @run.cancel_requested?, "inspection" => inspection}
    end

    # A restored run is read-only. Whether its original repository and worktree exist here is reported as a state,
    # never as a path, and a missing one is not an error.
    def inspection
      return unless Run.inspected?(@run.path)
      repo = @run.state.dig("config", "repo")
      {"read_only" => true, "repository" => repo.is_a?(String) && File.directory?(repo) ? "available" : "unavailable", "worktree" => File.directory?(File.join(@run.directory, "worktree")) ? "available" : "unavailable"}
    end

    def ticket_summary
      ticket = @run.state["ticket"]
      summary = ticket.slice("id", "title")
      pr = ticket["pull_request"]
      return summary unless Workflows::AdoptPr.adopted?(@run.workflow) && pr.is_a?(Hash)
      summary.merge("pull_request" => pr.slice("repository", "number", "base_sha", "head_sha"))
    end

    def activity(events, after)
      after ||= [events.length - PAGE, 0].max
      raise Error, "event cursor is outside this run" unless after.is_a?(Integer) && after.between?(0, events.length)
      page = events.slice(after, PAGE).map { |row| public_event(row) }
      {"after" => after, "next_cursor" => after + page.size, "events" => page}
    end

    def public_event(row)
      fields = row.slice(*EVENT_FIELDS)
      return fields unless row["e"] == "edge" && row["to"] == "BUILD"
      fields.merge(row.slice("finding_id"), "reason" => public_edge_reason(row))
    end

    def public_edge_reason(row)
      reason = row.fetch("reason", "")
      return reason[/\AThe proof command failed \(exit -?\d+\)/] || "The proof command failed" if row["from"] == "VALIDATE"
      return "The review app failed a deployment or scenario check" if row["from"] == "REVIEW-APP"
      preview = ArtifactPreview.new("verification", "reason" => PrGraph::ContentScan.redact(reason)).content
      preview&.fetch("reason", nil) || "Gate failed"
    end
  end
end
