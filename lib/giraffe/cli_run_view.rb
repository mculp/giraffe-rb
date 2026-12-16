# frozen_string_literal: true

require_relative "graph_view"

module Giraffe
  class CliRunView
    def initialize(run, view: GraphView.new(run))
      @run, @view = run, view
    end

    def graph = view.snapshot

    def events(after:) = view.events(after: after)

    def status
      snapshot = graph
      {"path" => run.path, "status" => snapshot["status"], "questions" => run.state["questions"], "error" => run.state["error"],
       "cancel_requested" => run.cancel_requested?, "graph" => snapshot, "sync" => snapshot["storage"]}
    end

    private

    attr_reader :run, :view
  end
end
