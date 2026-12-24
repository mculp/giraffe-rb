# frozen_string_literal: true

require_relative "contract"
require_relative "validation"
require_relative "prerequisites"

module Giraffe
  module Workflows
    # Use the candidate and the actual prerequisite attempts, not a display
    # label or the journal cursor. Repairing a build invalidates its old gates.
    class Progress
      ATTEMPT_KEYS = %w[attempt_id iteration result candidate_sha approved_at actor request_id note started_at finished_at
                        evidence_sha256 tool_version resolved_inputs outputs outputs_ref outputs_sha256 selection
                        required_checks reason_code evidence warnings
                        definition settings_sha256 evidence_digests].freeze
      def initialize(state:, graph:)
        @plan = state.dig("config", "workflow_snapshot")
        @records = state.dig("runtime", "workflow_progress").then { |rows| rows.is_a?(Hash) ? rows : {} }
        @config = state["config"]
        @graph = graph
        @subjects = {}
      end

      def candidate
        builds = graph["artifacts"].select { |a| a["family"] == "build_manifest" && a["status"] == "current" }
        builds.first["candidate_sha"] if builds.one?
      end

      # What a node's result rests on. When any of it changes, the result is stale and the node runs again.
      def subject(node)
        subjects[node.fetch("id")] ||= Contract.digest(basis(node) + [NodeTypes.fetch(node["kind"]).pin(node, progress: self)].compact)
      end

      # Every added node has a coordinator attempt, unless the plan was pinned before they did.
      def attempted? = plan.key?("node_types")

      # An inserted gate changes the plan's own digest. Existing nodes stay
      # bound to the pinned base, so earlier attempts and evidence remain valid.
      def base_digest = plan.values_at("base_digest", "digest").compact.first

      def commit(node)
        judged = attempted? ? prerequisites.after_build?(node) : %w[VERIFY PUBLISH].include?(node["before"])
        candidate if judged
      end

      # What the node last recorded, current or not.
      def recorded(id) = records[id].then { |row| row.is_a?(Hash) ? row : {} }

      def tool_version(label)
        tools = config["workflow_tools"]
        tools.dig(label, "version") if tools.is_a?(Hash)
      end

      def current(node)
        record = records[node["id"]]
        record if record && record["subject"] == subject(node)
      end

      # The harness writes down what a node found before the coordinator closes its attempt. Both must say it is over.
      def completed?(node)
        record = current(node)
        return false unless record && record["status"] == "completed"
        !attempted? || graph["attempts"].dig(record["attempt_id"], "state") == "closed"
      end

      def attempts(node, status:)
        record = records[node["id"]]
        return [] unless record
        previous = record.fetch("history", []).map { |row| public_attempt(row, node: node, status: row["status"]) }
        previous + [public_attempt(record, node: node, status: status)]
      end

      def pending(stage)
        targets = gated_stages(stage)
        group = plan["nodes"].select { |node| targets.include?(node["before"]) }
        ordered = plan["steps"].filter_map { |id| group.find { |n| n["id"] == id } }
        ordered.find { |node| !completed?(node) }
      end

      def skipped?(stage) = Array(plan["skips"]).any? { |entry| entry.is_a?(Hash) && entry["node"] == stage }

      # Core stage plus any skipped core stages that feed it, so gates placed before a skipped stage still run.
      def gated_stages(stage, seen: [])
        return seen if seen.include?(stage)
        seen << stage
        core_parents(stage).each { |parent| gated_stages(parent, seen: seen) if skipped?(parent) }
        seen
      end

      def assert_ready!(stage)
        raise Invalid, "This engine cannot execute the pinned workflow." unless Contract.compatible?(plan)
        Validation.new(config).plan!(plan)
        raise Invalid, "The workflow ends before #{stage}." unless plan["steps"].include?(stage)
        gate = pending(stage)
        raise Invalid, "#{stage} requires #{gate['name']}." if gate
      end

      private

      attr_reader :plan, :records, :config, :graph, :subjects

      def prerequisites = @prerequisites ||= Prerequisites.new(plan)

      def basis(node)
        before = node.fetch("before")
        stages = attempted? ? prerequisites.stages(node) : Contract::DEPENDENCIES.fetch(before)
        attempts = stages.map { |name| last_completed(name) }
        attempts << last_repair if before == "BUILD" && last_repair
        [base_digest, node.fetch("id"), attempts, commit(node), *waited_for(node)]
      end

      # A plan pinned before attempts existed never counted the added nodes a node waits for.
      def waited_for(node)
        return [] unless attempted?
        [prerequisites.nodes(node).map { |other| [other["id"], recorded(other["id"])["attempt_id"], subject(other)] }]
      end

      # Each repair needs fresh gates before Build, even with the same Plan and Worktree.
      def last_repair
        triggers = Array(plan["loops"]).filter_map { |entry| entry["trigger"] if entry.is_a?(Hash) && entry["target"] == "BUILD" }
        edge = graph.fetch("edges", []).reverse_each.find do |row|
          row["to"] == "BUILD" && (row["from"] == "VERIFY" || row["finding_id"] || triggers.include?(row["from"]))
        end
        edge&.fetch("from_attempt_id")
      end

      def public_attempt(row, node:, status:)
        status = "superseded" if row["subject"] != subject(node)
        row.slice(*ATTEMPT_KEYS).merge("state" => status)
      end

      def core_parents(id, seen: [])
        Array(plan.dig("dependencies", id)).flat_map do |dep|
          next [] if seen.include?(dep)
          seen << dep
          Contract::STAGES.include?(dep) ? [dep] : core_parents(dep, seen: seen)
        end
      end

      def last_completed(name)
        rows = graph["attempts"].values.select { |a| a["node"] == name && a["state"] == "closed" }
        rows.max_by { |row| row["done_seq"] }&.fetch("attempt_id")
      end
    end
  end
end
