# frozen_string_literal: true

require_relative "cli_status"
require_relative "graph_view"

module Giraffe
  class CliRunView
    def initialize(run, view: GraphView.new(run))
      @run, @view = run, view
    end

    def graph = view.snapshot

    def events(after:) = view.events(after: after)

    def status(command: "status") = CliStatus.for(run, graph: graph, command: command)

    private

    attr_reader :run, :view
  end
end
