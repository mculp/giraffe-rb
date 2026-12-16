# frozen_string_literal: true

require_relative "progress"

module Giraffe
  module Workflows
    # Overlay the pinned steps on recorded coordinator evidence. This is a
    # read model. A gate can suppress readiness but cannot award a core pass.
    class Projection
      SUMMARY = %w[id name scope version digest finish].freeze
      def initialize(run, view)
        @plan, @state = run.workflow, run.state
        @progress = Progress.new(@state, view["state"])
      end

      def apply(snapshot)
        return snapshot unless @plan && customized?
        @core = snapshot["nodes"].to_h { |row| [row["id"], row] }
        @extra = @plan["nodes"].to_h { |row| [row["id"], row] }
        project(snapshot)
      end

      private

      def workflow_revision_id = @state.dig("workflow_revision", "id") || 1

      def customized? = @plan["id"] != "default" || @plan["nodes"].any? || @plan["finish"] != "DONE" || @plan["settings"].any? || workflow_revision_id > 1
      def summary = @plan.slice(*SUMMARY)

      def project(snapshot)
        definition = definition_for(snapshot.fetch("definition"))
        rows = @plan["steps"].map { |id| @extra.key?(id) ? added(@extra[id]) : core(id) }
        snapshot.merge("nodes" => rows + unscheduled, "workflow" => summary, "workflow_revision_id" => workflow_revision_id,
                       "definition" => definition, "graph_version" => Digest::SHA256.hexdigest(JSON.generate(definition)),
                       "commands" => snapshot["commands"] | ["approve"])
      end

      def unscheduled = @core.except(*@plan["steps"]).values

      def definition_for(core)
        nodes = core["nodes"].merge(@extra.transform_values { |n| n.slice("kind", "name") })
        dependencies = core["dependencies"].merge(@plan["dependencies"])
        other_edges = core["legal_edges"] - edges_for(core["dependencies"])
        {"nodes" => nodes, "dependencies" => dependencies, "legal_edges" => edges_for(dependencies) | other_edges, "workflow" => summary}
      end

      def edges_for(dependencies) = dependencies.flat_map { |id, inputs| inputs.map { |parent| [parent, id] } }

      def core(id)
        row = @core.fetch(id).merge("dependencies" => @plan["dependencies"].fetch(id))
        pending = @progress.pending(id)
        return row unless pending && row["status"] == "runnable"
        row.merge("status" => "blocked", "blocked_reasons" => ["Waiting for #{pending['name']}"])
      end

      def added(node)
        result = @progress.current(node)
        status = result ? recorded_status(result) : readiness(node)
        node.slice("id", "kind", "name", "before", "tool").merge(fields(node, result, status)).merge(tool_report(node, result))
      end

      REPORT = %w[tool_version resolved_inputs selection required_checks evidence reason_code warnings
                  definition settings_sha256 evidence_digests].freeze

      # What a reviewer may read of a tool attempt: whitelisted fields of the gate's own record, never argv.
      def tool_report(node, record)
        return {} unless node["kind"] == "tool" && record
        {"report" => record.slice(*REPORT).merge("tool" => node["tool"])}
      end

      def fields(node, record, status)
        {"dependencies" => @plan["dependencies"][node["id"]], "status" => status, "artifacts" => [],
         "attempts" => @progress.attempts(node, status), "blocked_reasons" => reasons(node, record, status),
         "candidate_sha" => record&.dig("candidate_sha"), "approved_at" => record&.dig("approved_at")}.compact
      end

      def reasons(node, record, status)
        return [record["result"]] if status == "failed"
        return [record["note"] || "Changes requested"] if status == "changes_requested"
        return [] unless status == "blocked"
        parents = @plan["dependencies"][node["id"]].map { |id| @extra.dig(id, "name") || id }
        parents.empty? ? [] : ["Waiting for #{parents.join(' + ')}"]
      end

      def recorded_status(record)
        return record["status"] if %w[completed failed changes_requested].include?(record["status"])
        return @state["status"] if %w[cancelled paused waiting_for_answers].include?(@state["status"])
        "active"
      end

      def readiness(node)
        return "blocked" unless @core.dig(node["before"], "status") == "runnable"
        return "blocked" if %w[cancelled planned verified].include?(@state["status"])
        node["after"].all? { |id| @progress.current(@extra.fetch(id))&.dig("status") == "completed" } ? "runnable" : "blocked"
      end
    end
  end
end
