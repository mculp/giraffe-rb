# frozen_string_literal: true

require_relative "contract"
require_relative "validation"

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
        @tools = state.dig("config", "workflow_tools")
        @config = state["config"]
        @graph = graph
      end

      def candidate
        builds = graph["artifacts"].select { |a| a["family"] == "build_manifest" && a["status"] == "current" }
        builds.first["candidate_sha"] if builds.one?
      end

      def subject(node)
        attempts = Contract::DEPENDENCIES.fetch(node.fetch("before")).map { |name| last_completed(name) }
        attempts << last_repair if node["before"] == "BUILD" && last_repair
        parts = [base_digest, node.fetch("id"), attempts, commit(node)]
        Contract.digest(node["kind"] == "tool" ? parts << tool_pin(node) : parts)
      end

      # An inserted gate changes the plan's own digest. Existing nodes stay
      # bound to the pinned base, so earlier attempts and evidence remain valid.
      def base_digest = plan.values_at("base_digest", "digest").compact.first

      def commit(node) = %w[VERIFY PUBLISH].include?(node["before"]) ? candidate : nil

      def current(node)
        record = records[node["id"]]
        record if record && record["subject"] == subject(node)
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
        ordered.find { |node| current(node)&.fetch("status") != "completed" }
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

      attr_reader :plan, :records, :tools, :config, :graph

      # A tool node's result depends on the pinned tool version, its declared inputs and what the nodes
      # it reads produced for this candidate. Any change makes the earlier attempt stale.
      def tool_pin(node)
        version = (tools.is_a?(Hash) ? tools : {}).dig(node["tool"], "version")
        inputs = node.fetch("inputs", {}).transform_values { |binding| pin_input(binding) }
        {"tool" => node["tool"], "version" => version, "inputs" => inputs}
      end

      def pin_input(binding)
        from = binding["from"]
        return binding["value"] unless from
        upstream = records[from["node"]].then { |row| row.is_a?(Hash) ? row : {} }
        {"from" => from, "attempt_id" => upstream["attempt_id"], "subject" => upstream["subject"],
         "outputs_digest" => upstream.values_at("outputs_sha256", "outputs").compact.first}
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
