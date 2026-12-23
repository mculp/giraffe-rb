# frozen_string_literal: true

require "set"

module Giraffe
  class Runs
    # Condense the Observer roll-up without copying child records or launch messages into the listing.
    module Hierarchy
      def self.of(row, snapshot:, catalog:)
        kind = row["kind"] if RunCreation::KINDS.include?(row["kind"])
        fields = {kind: kind, parent_run_id: parent_id(row)}.compact
        return fields unless kind == "project" && snapshot["children"]
        fields.merge(project(snapshot, catalog: catalog))
      end

      def self.parent_id(row)
        id = row["parent_run_id"]
        id if id.is_a?(String) && id.match?(PrGraph::EventLog::UUID)
      end

      def self.project(snapshot, catalog:)
        children = snapshot.fetch("children")
        {project_mode: snapshot["project_mode"], child_count: children.size,
         delivered_count: delivered(children, ids: delivered_ids(catalog)), child_launch_error_count: snapshot["child_launch_errors"].to_h.size}.compact
      end

      # Presets wait for each child's delivered status. The full catalog includes children outside --limit.
      def self.delivered(children, ids:)
        children.count { |child| child["run_state"] != "not_started" && ids.include?(child["child_run_id"]) }
      end

      def self.delivered_ids(catalog) = catalog.filter_map { |row| row["run_id"] if row["status"] == "delivered" }.to_set
    end
  end
end
