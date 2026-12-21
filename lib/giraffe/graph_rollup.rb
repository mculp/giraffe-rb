# frozen_string_literal: true

require_relative "graph_rollup/attention"
require_relative "graph_rollup/pinned"
require_relative "graph_rollup/project_fields"

module Giraffe
  # Read-only roll-up of a project or milestone run's children. Derived on read from recorded
  # child run IDs and live child runs; nothing is written, created or launched here.
  class GraphRollup
    PARENT_KINDS = %w[project milestone].freeze
    NOUN = {"project" => "milestone", "milestone" => "issue"}.freeze

    def self.applies?(run) = PARENT_KINDS.include?(run.state["kind"])

    def initialize(run:, own_snapshot:, snapshotter:, options: {})
      @run, @own, @snapshotter = run, own_snapshot, snapshotter
      @child_loader = options[:child_loader].then { |fn| fn || ->(parent, id) { default_load_child(parent, id: id) } }
      @pinned = Pinned.new(loader: child_loader, current_project: options[:current_project])
    end

    def call
      rows, items = walk(run, snapshot: own, ancestors: [])
      {"children" => rows, "needs_attention" => Attention.summarize(items)}.merge(pinned.fields(run)).merge(ProjectFields.parent_fields(run))
    end

    private

    attr_reader :run, :own, :snapshotter, :child_loader, :pinned

    def walk(current_run, snapshot:, ancestors:)
      path = ancestors + [current_run.id]
      items = Attention.own(current_run, snapshot: snapshot, path: path)
      ctx = {run: current_run, snapshot: snapshot, path: path, items: items}
      rows = current_run.state.fetch("children", {}).map { |node, rec| build_row(ctx, node: node, record: rec) } + pinned.unstarted(current_run)
      [rows, items]
    end

    def build_row(ctx, node:, record:)
      child = child_loader.call(ctx[:run], record["child_run_id"])
      row = base_row(ctx, node: node, record: record, child: child)
      row = enrich_row(ctx, row: row, child: child) if child
      apply_launch_failure(ctx, node: node, row: row, child: child)
    end

    def enrich_row(ctx, row:, child:)
      child_snapshot = snapshotter.call(child)
      nested_rows, nested_items = child_details(child, child_snapshot: child_snapshot, path: ctx[:path])
      ctx[:items].concat(nested_items)
      extra = ProjectFields.child_fields(ctx[:run], node: row["node"], child: child, snapshot: child_snapshot)
      merge_progress(row.merge(extra), child: child, snapshot: child_snapshot, nested: [nested_rows, nested_items])
    end

    def merge_progress(row, child:, snapshot:, nested:)
      nested_rows, nested_items = nested
      progress = PARENT_KINDS.include?(child.state["kind"]) ? nested_progress(nested_rows) : stage_progress(snapshot)
      row.merge("run_state" => run_state_of(child, snapshot: snapshot, items: nested_items), "progress" => progress,
                "needs_attention" => nested_items.sum { |item| item["count"] })
    end

    def child_details(child, child_snapshot:, path:)
      return walk(child, snapshot: child_snapshot, ancestors: path) if PARENT_KINDS.include?(child.state["kind"])
      [[], Attention.own(child, snapshot: child_snapshot, path: path + [child.id])]
    end

    def apply_launch_failure(ctx, node:, row:, child:)
      return row unless ctx[:run].state.fetch("child_launches", {})[node] == "failed"
      ctx[:items] << launch_failure_item(ctx, node: node, child: child)
      row.merge("run_state" => "failed", "needs_attention" => row["needs_attention"].to_i + 1)
    end

    def launch_failure_item(ctx, node:, child:)
      message = ctx[:run].state.fetch("child_launch_errors", {})[node].to_s
      reason = message.empty? ? "child launch failed" : "child launch failed: #{message}"
      Attention.entry("failed", reason: reason, target: {"run_ids" => ctx[:path].dup, "node_id" => nil}, run: [child, ctx[:run]].compact.first)
    end

    def base_row(ctx, node:, record:, child:)
      parent = ctx[:run]
      row = {"node" => node, "title" => title_of(parent, node: node, child: child), "child_run_id" => record["child_run_id"],
             "kind" => child&.state&.dig("kind") || NOUN[parent.state["kind"]], "run_state" => "not_started",
             "progress" => nil, "outcome" => record["outcome"], "waiting_on" => nil, "needs_attention" => 0}
      child ? row : row.merge("waiting_on" => waiting_reason(parent, snapshot: ctx[:snapshot], node: node))
    end

    def waiting_reason(parent, snapshot:, node:)
      parent_row = snapshot["nodes"].find { |c| c["id"] == node }
      launch = parent.state.fetch("child_launches", {})[node]
      parent_row&.fetch("reason", nil) || (launch == "intent" ? "launch recorded; child not started yet" : "not started")
    end

    def title_of(parent, node:, child:)
      child&.state&.dig("ticket", "title") || pinned.title_for(parent, node: node)
    end

    def stage_progress(snapshot)
      scoped = snapshot["nodes"].reject { |n| n["run_state"].nil? || n["run_state"] == "out_of_scope" }
      {"completed" => scoped.count { |n| n["run_state"] == "completed" }, "total" => scoped.size}
    end

    def nested_progress(rows)
      rows.empty? ? nil : {"completed" => rows.count { |r| r["run_state"] == "completed" }, "total" => rows.size}
    end

    def run_state_of(child, snapshot:, items:)
      attention_state(items) || active_state(child, snapshot: snapshot)
    end

    def attention_state(items)
      kinds = items.map { |item| item["kind"] }
      return "failed" if kinds.include?("failed")
      return "parked" if kinds.include?("parked")
      "waiting_for_answers" if kinds.include?("approval") || kinds.include?("question")
    end

    def active_state(child, snapshot:)
      return "queued" if child.state["status"] == "queued"
      snapshot["terminal"] ? "completed" : "running"
    end

    def default_load_child(parent, id:)
      path = File.join(parent.config["runs_dir"], id.to_s, "run.jsonl")
      File.file?(path) ? Run.load(path) : nil
    rescue Error
      nil
    end
  end
end
