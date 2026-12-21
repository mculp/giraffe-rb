# frozen_string_literal: true

require_relative "observer/bot_feedback_warnings"
require_relative "observer/catalog"
require_relative "observer/event_page"
require_relative "observer/evidence"
require_relative "observer/run_snapshot"
require_relative "observer/artifact"
require_relative "observer/completion"
require_relative "observer/diagnostics"
require_relative "observer/interruption_summary"
require_relative "observer/usage_summary"
require_relative "observer/workflow_revisions"
require_relative "observer/worktree_summary"
require_relative "artifact_integrity"
require_relative "storage_summary"
require_relative "graph_view"
require_relative "call_ledger"
require_relative "harness"

module Giraffe
  # Polling returns metadata only. An explicit request to Observer::Artifact
  # reads a selected record without loading its backend.
  class Observer
    def initialize(directory)
      @directory = directory
    end

    def read(id = nil, after: nil, &decorate)
      catalog = Catalog.new(directory)
      result = {"schema_version" => 1, "runs" => catalog.rows, "skipped" => catalog.skipped}
      result["run"] = details_for(catalog, id: id, after: after, &decorate) if id
      result
    end

    private

    attr_reader :directory

    def details_for(catalog, id:, after:)
      run = catalog.open(id)
      data = RunSnapshot.new(run, catalog: catalog).snapshot(after: after)
      catalog.rows.find { |row| row["run_id"] == id }.merge!(data.slice("status", "revision"))
      yield(run, data) if block_given?
      data
    end
  end
end
