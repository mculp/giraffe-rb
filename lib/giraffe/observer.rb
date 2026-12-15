# frozen_string_literal: true

require_relative "observer/catalog"
require_relative "observer/artifact"
require_relative "graph_view"
require_relative "call_ledger"
require_relative "harness"

module Giraffe
  # Polling returns metadata only. An explicit request to Observer::Artifact
  # reads a selected record without loading its backend.
  class Observer
    EVENT_FIELDS = %w[seq ts e node phase iteration kind pass n from to pr candidate_sha attempt_id].freeze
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
      @run = catalog.open(id)
      data = snapshot(after)
      catalog.rows.find { |row| row["run_id"] == id }.merge!(data.slice("status", "revision"))
      yield(@run, data) if block_given?
      data
    end

    def snapshot(after)
      view = @run.coordinator.recorded_view
      graph = GraphView.new(@run).snapshot(view)
      link_attempts(graph.fetch("nodes"), view.fetch("state"))
      selected(graph).merge(activity(view["state"].fetch("events"), after)).merge(details, "publication" => view["publication"])
    end

    # Keep the shared graph API stable. Inspector rows also identify the attempt
    # that produced each artifact and the result of earlier, closed attempts.
    def link_attempts(nodes, state)
      sources = state["artifacts"].to_h { |item| [item["artifact_id"], item["attempt_id"]] }
      nodes.each do |node|
        node["artifacts"].each { |item| annotate_artifact(item, sources) }
        node["attempts"].each { |row| row["result"] ||= state.dig("manifests", row["attempt_id"], "result", "state") }
      end
    end

    def annotate_artifact(item, sources)
      item["attempt_id"] = sources[item["artifact_id"]]
      item["preview_available"] = ArtifactPreview.supports?(item["family"])
    end

    def selected(graph)
      public = graph.slice("run_id", "revision", "cursor", "graph_version", "candidate_sha", "status", "terminal", "nodes", "error", "pr_mismatch")
      public.merge("storage" => storage(graph), "steps" => @run.workflow&.dig("steps") || Workflows::Contract.stages("PUBLISH"),
                   "workflow" => @run.workflow&.slice(*Workflows::Projection::SUMMARY),
                   "questions" => graph["questions"].map { |q| q.slice("text", "role", "attempt_id", "id", "kind", "candidate_sha", "node_id") })
    end

    def storage(graph)
      status = graph["storage"].slice("synced", "revision", "event_seq", "pending_checkpoint")
      status.merge("mode" => @run.state.dig("config", "store"), "failed" => !!graph["storage"]["error"])
    end

    def details
      ledger = CallLedger.new(@run)
      reserved = ledger.entries.values.select { |call| call["state"] == "started" }.sum { |call| call["charge"] }
      {"budget_usd" => @run.state.dig("config", "run_budget_usd"), "charged_usd" => ledger.spent, "reserved_usd" => reserved,
       "created_at" => @run.state["created_at"], "ticket" => @run.state["ticket"].slice("id", "title"), "cancel_requested" => @run.cancel_requested?}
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
