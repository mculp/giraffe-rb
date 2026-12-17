# frozen_string_literal: true

require_relative "run_summary"

module Giraffe
  # CLI status payload, retaining the completion report for local status output.
  module CliStatus
    def self.for(run, graph:, command: "status")
      payload(run, graph: graph).tap { |result| complete(result, run: run) if command == "status" }
    end

    def self.complete(result, run:)
      summary = RunSummary.for(run)
      result["completion"] = summary if summary.fetch("complete") || summary["status"] == "cancelled"
    end

    def self.payload(run, graph:)
      {"path" => run.path, "status" => graph["status"], "questions" => run.state["questions"], "error" => run.state["error"],
       "cancel_requested" => run.cancel_requested?, "graph" => graph, "sync" => graph["storage"]}
    end
  end
end
