# frozen_string_literal: true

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
    def initialize(directory, catalog: nil)
      @directory, @catalog = directory, catalog
    end

    # An observer whose reads share one scan of the directory, for a caller that opens many runs in one pass.
    def scanned = self.class.new(directory, catalog: Catalog.new(directory))

    def read(id = nil, after: nil, &decorate)
      scan = catalog || Catalog.new(directory)
      result = {"schema_version" => 1, "runs" => scan.rows, "skipped" => scan.skipped}
      id ? result.merge(details_for(scan, id: id, after: after, &decorate)) : result
    end

    private

    attr_reader :directory, :catalog

    # The selected row comes from the same state as its details, so its costs belong to the revision it reports.
    def details_for(scan, id:, after:)
      run = scan.open(id)
      data = RunSnapshot.new(run, catalog: scan).snapshot(after: after)
      selected = scan.row_for(run).merge(data.slice("status", "revision"))
      yield(run, data) if block_given?
      {"runs" => scan.rows.map { |row| row["run_id"] == id ? selected : row }, "run" => data}
    end
  end
end
