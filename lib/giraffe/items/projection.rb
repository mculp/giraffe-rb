# frozen_string_literal: true

require_relative "revision_replay"
require_relative "status_map"
require_relative "done_means"
require_relative "owner"
require_relative "evidence"
require_relative "decision"
require_relative "run_item"

module Giraffe
  module Items
    ProjectedNode = Data.define(:run, :node, :question, :status, :evidence, :decision)

    # Projects a Giraffe run's authoritative graph nodes into deterministic native Orca Item specifications.
    class Projection
      def self.control(config, input:)
        run_id = input.values_at("id", "run_id").compact.first
        raise Control::Refusal, "invalid" unless PrGraph::EventLog::UUID.match?(run_id.to_s)
        new(config["runs_dir"], config: config).call(run_id, at_revision: input["at_revision"])
      end

      def initialize(runs_dir, config: nil)
        @runs_dir, @config = runs_dir, config
      end

      def call(run_id, at_revision: nil)
        RevisionReplay.new(runs_dir, config: config).open(run_id, at_revision: at_revision) { |source| build(source) }
      end

      private

      attr_reader :runs_dir, :config

      def build(source)
        run = source.snapshot
        nodes = projected_nodes(run)
        items = project_all(run, nodes: nodes, source: source)
        parent = RunItem.new(run: run, items: items, actions: source.actions)
        envelope(run, parent: parent, items: items)
      end

      def envelope(run, parent:, items:)
        wf_rev = run.fetch("workflow_revision_id", 1).then { |value| value.nil? ? 1 : value }.to_s
        {"schema_version" => 1, "run_id" => run.fetch("run_id"), "revision" => run.fetch("revision"),
         "workflow_revision_id" => wf_rev, "run_status" => run.fetch("status"), "candidate_sha" => run["candidate_sha"],
         "ticket" => run.fetch("ticket"), "available_actions" => parent.available_actions,
         "run_item" => parent.to_h, "items" => items}
      end

      def projected_nodes(run)
        order = Array(run["steps"])
        kept = Array(run["nodes"]).reject { |node| excluded?(node) }
        kept.sort_by { |node| order.index(node["id"]) || order.size }
      end

      def excluded?(node)
        node["retired"] == true || node["status"] == "retired" || node["run_state"] == "out_of_scope"
      end

      def project_all(run, nodes:, source:)
        helpers = collaborators(run, nodes: nodes, source: source)
        nodes.map { |node| project_node(run, node: node, helpers: helpers) }
      end

      def collaborators(run, nodes:, source:)
        by_id = nodes.to_h { |node| [node["id"], node] }
        {status: StatusMap.new(run: run, nodes_by_id: by_id), done: DoneMeans.new(run: run),
         owner: Owner.new(run: run, config: config), decision: Decision.new(run: run),
         evidence: evidence_for(run, source: source), next_links: next_links_map(run, nodes: nodes), kept_ids: by_id.keys}
      end

      def evidence_for(run, source:)
        Evidence.new(run: run, real_run_dir: source.real_run_dir, artifact_reader: source.artifact_reader)
      end

      def project_node(run, node:, helpers:)
        question = question_for(run, node: node)
        status = helpers[:status].resolve(node, question: question)
        evidence = helpers[:evidence].for(node, status: status, question: question)
        decision = helpers[:decision].for(node, status: status, question: question)
        assemble_item(ProjectedNode.new(run: run, node: node, question: question, status: status, evidence: evidence, decision: decision), helpers: helpers)
      end

      def assemble_item(ctx, helpers:)
        run_id = ctx.run.fetch("run_id")
        deps = Array(ctx.node["dependencies"]).select { |id| helpers[:kept_ids].include?(id) }.map { |id| key(run_id: run_id, node_id: id) }
        base_fields(ctx, helpers: helpers).merge(evidence_fields(ctx.evidence), "dependencies" => deps,
                                                 "next_step_links" => helpers[:next_links].fetch(ctx.node["id"], []),
                                                 "decision" => ctx.decision)
      end

      def base_fields(ctx, helpers:)
        label = ctx.node.values_at("name", "id").compact.first
        {"external_key" => key(run_id: ctx.run.fetch("run_id"), node_id: ctx.node["id"]), "node_id" => ctx.node["id"],
         "kind" => ctx.node["kind"].nil? ? "stage" : ctx.node["kind"], "title" => "#{label} — #{ctx.run.dig('ticket', 'id')}",
         "done_means" => helpers[:done].for(ctx.node), "owner" => helpers[:owner].for(ctx.node, question: ctx.question)}.merge(status_fields(ctx))
      end

      def status_fields(ctx)
        {"status" => ctx.status.status, "status_note" => ctx.status.status_note,
         "cancel_reason" => ctx.status.cancel_reason, "attempt_count" => ctx.node["attempts"].size}
      end

      def evidence_fields(evidence)
        {"candidate_sha" => evidence.candidate_sha, "artifact_digest" => evidence.artifact_digest,
         "artifacts" => evidence.artifacts, "evidence_key" => evidence.evidence_key,
         "evidence_markdown" => evidence.evidence_markdown, "evidence_files" => evidence.evidence_files}
      end

      def question_for(run, node:)
        attempts = Array(node["attempts"]).map { |row| row["attempt_id"] }
        Array(run["questions"]).find do |q|
          q["node_id"] == node["id"] || (q["attempt_id"] && attempts.include?(q["attempt_id"])) ||
            (q["kind"] == "recurrence_stop" && node["id"] == "VERIFY")
        end
      end

      def next_links_map(run, nodes:)
        run_id = run.fetch("run_id")
        map = Hash.new { |h, k| h[k] = [] }
        nodes.each { |node| Array(node["dependencies"]).each { |dep| map[dep] << key(run_id: run_id, node_id: node["id"]) } }
        map
      end

      def key(run_id:, node_id:) = "giraffe:#{run_id}:#{node_id}"
    end
  end
end
