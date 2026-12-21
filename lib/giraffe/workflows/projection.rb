# frozen_string_literal: true

require_relative "progress"

module Giraffe
  module Workflows
    # Overlay the pinned steps on recorded coordinator evidence. This is a
    # read model. A gate can suppress readiness but cannot award a core pass.
    class Projection
      SUMMARY = %w[id name scope version digest finish project_mode].freeze
      REPORT = %w[tool_version resolved_inputs selection required_checks evidence reason_code warnings
                  definition settings_sha256 evidence_digests].freeze

      def self.summary_of(workflow, kind:)
        return unless workflow
        summary = workflow.slice(*SUMMARY)
        kind == "project" ? summary.reject { |key, value| key == "project_mode" && value.nil? } : summary.except("project_mode")
      end

      def initialize(run:, view:)
        @plan, @state = run.workflow, run.state
        @progress = Progress.new(state: state, graph: view["state"])
      end

      def apply(snapshot)
        return snapshot unless plan && customized?
        @core_nodes = snapshot["nodes"].to_h { |row| [row["id"], row] }
        @extra_nodes = plan["nodes"].to_h { |row| [row["id"], row] }
        project(snapshot)
      end

      private

      attr_reader :plan, :state, :progress, :core_nodes, :extra_nodes

      def workflow_revision_id = state.dig("workflow_revision", "id").then { |id| id.nil? ? 1 : id }

      def customized?
        plan["id"] != "default" || plan["nodes"].any? || plan["finish"] != "DONE" ||
          plan["settings"].any? || workflow_revision_id > 1 || graph_edited?
      end

      def graph_edited? = %w[edges removed loops skips].any? { |key| Array(plan[key]).any? }
      def summary = self.class.summary_of(plan, kind: state["kind"])

      def project(snapshot)
        definition = definition_for(snapshot.fetch("definition"))
        rows = plan["steps"].map { |id| extra_nodes.key?(id) ? added(extra_nodes[id]) : core(id) }
        snapshot.merge("nodes" => rows + unscheduled, "workflow" => summary, "workflow_revision_id" => workflow_revision_id,
                       "definition" => definition, "graph_version" => Digest::SHA256.hexdigest(JSON.generate(definition)),
                       "commands" => snapshot["commands"] | ["approve"])
      end

      def unscheduled = core_nodes.except(*plan["steps"]).values

      def definition_for(definition)
        nodes = definition["nodes"].merge(extra_nodes.transform_values { |n| n.slice("kind", "name") })
        dependencies = definition["dependencies"].merge(plan["dependencies"])
        other_edges = definition["legal_edges"] - edges_for(definition["dependencies"])
        {"nodes" => nodes, "dependencies" => dependencies, "legal_edges" => edges_for(dependencies) | other_edges, "workflow" => summary}
      end

      def edges_for(dependencies) = dependencies.flat_map { |id, inputs| inputs.map { |parent| [parent, id] } }

      def core(id)
        row = core_nodes.fetch(id).merge("dependencies" => plan["dependencies"].fetch(id))
        pending = progress.pending(id)
        return row unless pending && row["status"] == "runnable"
        row.merge("status" => "blocked", "blocked_reasons" => ["Waiting for #{pending['name']}"])
      end

      def added(node)
        result = progress.current(node)
        status = result ? recorded_status(result) : readiness(node)
        node.slice("id", "kind", "name", "before", "tool").merge(fields(node, record: result, status: status)).merge(tool_report(node, record: result))
      end

      # What a reviewer may read of a tool attempt: whitelisted fields of the gate's own record, never argv.
      def tool_report(node, record:)
        return {} unless node["kind"] == "tool" && record
        {"report" => record.slice(*REPORT).merge("tool" => node["tool"])}
      end

      def fields(node, record:, status:)
        {"dependencies" => plan["dependencies"][node["id"]], "status" => status, "artifacts" => [],
         "attempts" => progress.attempts(node, status: status), "blocked_reasons" => reasons(node, record: record, status: status),
         "candidate_sha" => record&.dig("candidate_sha"), "approved_at" => record&.dig("approved_at")}.compact
      end

      def reasons(node, record:, status:)
        return [record["result"]] if status == "failed"
        return [record["note"].then { |note| note ? note : "Changes requested" }] if status == "changes_requested"
        return [] unless status == "blocked"
        parents = plan["dependencies"][node["id"]].reject { |id| progress.skipped?(id) }.map { |id| extra_nodes.dig(id, "name").then { |name| name ? name : id } }
        parents.empty? ? [] : ["Waiting for #{parents.join(' + ')}"]
      end

      def recorded_status(record)
        return record["status"] if %w[completed failed changes_requested].include?(record["status"])
        return state["status"] if %w[cancelled paused waiting_for_answers].include?(state["status"])
        "active"
      end

      def readiness(node)
        return "blocked" unless stage_runnable?(node["before"])
        return "blocked" if %w[cancelled planned verified].include?(state["status"])
        node["after"].all? { |id| progress.current(extra_nodes.fetch(id))&.dig("status") == "completed" } ? "runnable" : "blocked"
      end

      def stage_runnable?(stage)
        return true if core_nodes.dig(stage, "status") == "runnable"
        progress.skipped?(stage) && core_nodes.any? { |id, row| row["status"] == "runnable" && progress.gated_stages(id).include?(stage) }
      end
    end
  end
end
