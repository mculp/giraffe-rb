# frozen_string_literal: true

require "digest"
require "fileutils"
require "forwardable"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../../lib/giraffe/graph_view"

module WorkflowGraphViewSupport
  ROOT = File.expand_path("../..", __dir__)
  BIN = File.join(ROOT, "bin", "giraffe")
  GRAPH = JSON.parse(File.read(File.join(ROOT, "references", "execution-contract-v1.json"))).fetch("graph")
  POLICY = JSON.parse(File.read(File.join(ROOT, "references", "coordinator-policy-v1.json")))
  NODES = POLICY.fetch("nodes").keys
  QUIET = {"current_candidate" => nil, "terminal" => false, "runnable" => [], "blocked" => {}}.freeze
  COMMANDS = %w[answer resume cancel].freeze
  RETIRED_REASON = "retired legacy node; BUILD's own self_review output is the review evidence"

  FakeCoordinator = Data.define(:policy, :state, :projection) do
    def read_view = {"state" => state, "projection" => projection}
    def snapshot = state
  end

  # Wraps a real run while swapping its coordinator or store without subclassing SimpleDelegator.
  class RunStandIn
    extend Forwardable

    def_delegators :subject, :id, :path, :config, :state, :graph, :workflow, :directory, :questions,
                   :execution_path, :events, :status, :kind, :children, :parent_run_id

    attr_reader :coordinator, :store

    def initialize(subject, coordinator: subject.coordinator, store: subject.store)
      @subject, @coordinator, @store = subject, coordinator, store
    end

    private

    attr_reader :subject
  end

  # Computes expected run_state, reason, retired, and review_evidence fields from contract rules.
  class RowScoper
    def initialize(row) = (@row = row)

    def call
      state, reason = state_and_reason
      result = row.merge("run_state" => state, "reason" => reason)
      result = result.merge("retired" => true) if row["id"] == "SELF-REVIEW"
      row["id"] == "BUILD" ? result.merge("review_evidence" => self_reviews) : result
    end

    private

    attr_reader :row

    def self_reviews = row["artifacts"].select { |item| item["family"] == "self_review" }

    def state_and_reason
      return [nil, RETIRED_REASON] if row["id"] == "SELF-REVIEW" && row["attempts"].empty?
      return ["running", "attempt in progress"] if %w[active waiting_for_answers paused cancelled].include?(row["status"])
      return ["completed", "result recorded"] if row["status"] == "completed"
      return ["failed", row["blocked_reasons"].fetch(0, "attempt failed")] if row["status"] == "failed"
      pending_state_and_reason
    end

    def pending_state_and_reason
      return ["pending", "ready for the runner"] if row["status"] == "runnable"
      ["pending", row["blocked_reasons"].fetch(0, "waiting for #{row['dependencies'].join(' + ')}")]
    end
  end

  module Fixtures
    def setup
      @tmp = Dir.mktmpdir("giraffe-graph-view-test-")
      @repo = File.join(tmp, "app")
      Dir.mkdir(repo)
      @subject = Giraffe::Run.start(config, ticket: {"id" => "DEMO-1", "title" => "Show a greeting", "description" => "Show hello."})
    end

    def teardown = FileUtils.remove_entry(tmp)

    private

    attr_reader :tmp, :repo, :subject

    def config
      # Naming a model for INVESTIGATE runs it, so the plan is the contract's graph with no stage skipped.
      Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
        "store" => "local", "repo" => repo, "runs_dir" => File.join(tmp, "runs"), "github_repo" => "example/app",
        "checks" => [[RbConfig.ruby, "-e", "exit 0"]], "spec_command" => [RbConfig.ruby, "{spec}"], "runner" => "scripted",
        "models" => {"investigate" => "haiku"}))
    end

    def assert_same_json(expected, actual:, message: nil)
      assert_equal(JSON.pretty_generate(expected), JSON.pretty_generate(actual), message)
    end

    def state_of(attempts: [], artifacts: [], manifests: {}, events: 1)
      {"events" => Array.new(events) { |index| {"seq" => index + 1} }, "attempts" => attempts.to_h { |row| [row["attempt_id"], row] },
       "artifacts" => artifacts, "manifests" => manifests}
    end

    def attempt(node, id:, start_seq:, state: "open")
      {"attempt_id" => id, "node" => node, "iteration" => 1, "label" => "pg-#{node}", "state" => state, "start_seq" => start_seq}
    end

    def closed(node, id:, start_seq:)
      attempt(node, id: id, start_seq: start_seq, state: "closed").merge("done_seq" => start_seq + 1)
    end

    def manifest(state) = {"lease" => {}, "result" => {"state" => state}}

    def artifact(node, id:, family: "verification")
      {"family" => family, "node" => node, "attempt_id" => "a-#{node}", "producer" => "giraffe-harness", "input_sha" => "0" * 40,
       "candidate_sha" => nil, "content_type" => "application/json", "wake_id" => nil, "perspective" => "author", "covered_outcomes" => [],
       "e" => "artifact", "artifact_id" => id, "content_ref" => "run.artifacts/#{id}.blob", "content_sha256" => "f" * 64, "content_bytes" => 12,
       "v" => 1, "seq" => 1, "ts" => "2026-11-03T00:00:00Z", "status" => "current"}
    end

    def view_of(state = state_of, policy: POLICY, **projection)
      Giraffe::GraphView.new(RunStandIn.new(subject, coordinator: FakeCoordinator.new(policy, state, QUIET.merge(projection))))
    end

    def row_for(snapshot, node:) = snapshot["nodes"].find { |candidate| candidate["id"] == node }

    def status_of(node, attempts: [], runnable: [], manifests: {})
      row_for(view_of(state_of(attempts: attempts, manifests: manifests), "runnable" => runnable).snapshot, node: node)["status"]
    end

    def definition = {"nodes" => POLICY["nodes"], "dependencies" => GRAPH["dependencies"], "legal_edges" => GRAPH["legal_edges"]}

    def quiet_row(name, status: nil, **fields)
      default_status = POLICY["nodes"][name]["retired"] ? "retired" : "blocked"
      base = {"id" => name, "status" => status || default_status, "dependencies" => GRAPH["dependencies"][name],
              "attempts" => [], "blocked_reasons" => [], "artifacts" => []}.merge(fields.transform_keys(&:to_s))
      RowScoper.new(base).call
    end

    def asking(attempt_id) = [{"id" => "q1", "text" => "Which greeting?", "role" => "build", "attempt_id" => attempt_id}]

    def cli(*args)
      out, err, status = Open3.capture3(RbConfig.ruby, BIN, *args)
      [out, err, status.exitstatus]
    end
  end
end
