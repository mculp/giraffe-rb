# frozen_string_literal: true

require "minitest/autorun"
require "digest"
require "fileutils"
require "forwardable"
require "rbconfig"
require "tmpdir"
require_relative "../lib/giraffe/graph_view"

# Verifies Run#graph returns the contract graph via the event log and GraphView reads Run#graph directly.
class RunGraphTest < Minitest::Test
  GRAPH = JSON.parse(File.read(File.expand_path("../references/execution-contract-v1.json", __dir__))).fetch("graph")

  # A run that offers a view a graph of its own and a sync status, with no event log behind its store: a view
  # that reached through the store for the contract would fail on it.
  class RunWithAGraph
    extend Forwardable

    attr_reader :graph, :store
    def_delegators :subject, :id, :config, :state, :coordinator, :workflow, :directory, :questions, :execution_path,
                   :events, :status, :kind, :children, :parent_run_id, :open_questions, :pending_questions

    def initialize(subject, graph:)
      @subject = subject
      @graph = graph
      @store = Object.new.tap { |held| held.define_singleton_method(:sync_status) { {"mode" => "local", "synced" => false} } }
    end

    private

    attr_reader :subject
  end

  def setup
    @tmp = Dir.mktmpdir("giraffe-run-graph-test-")
    @repo = File.join(tmp, "app")
    Dir.mkdir(repo)
    @subject = Giraffe::Run.start(config, ticket: {"id" => "DEMO-1", "title" => "Show a greeting", "description" => "Show hello."})
  end

  def teardown = FileUtils.remove_entry(tmp)

  def test_a_run_answers_with_the_graph_its_contract_defines
    graph = subject.graph
    assert_equal GRAPH, graph
    assert_equal %w[nodes dependencies conditional_gates legal_edges], graph.keys
  end

  def test_a_run_asks_its_event_log_for_the_graph
    assert_equal GRAPH, subject.graph
    elsewhere = {"nodes" => %w[ONLY]}
    subject.store.define_singleton_method(:event_log) { Data.define(:contract).new(contract: {"graph" => elsewhere}) }
    assert_equal elsewhere, subject.graph
  end

  def test_a_graph_view_takes_its_definition_from_the_graph_the_run_answers_with
    graph = custom_graph
    snapshot = Giraffe::GraphView.new(RunWithAGraph.new(subject, graph: graph)).snapshot
    assert_equal [graph["dependencies"], [%w[TRIAGE DONE]]], snapshot["definition"].values_at("dependencies", "legal_edges")
    assert_equal [[]], snapshot["nodes"].map { |row| row["dependencies"] }.uniq
    assert_equal Digest::SHA256.hexdigest(JSON.generate(snapshot["definition"])), snapshot["graph_version"]
  end

  private

  attr_reader :tmp, :repo, :subject

  def custom_graph
    GRAPH.merge("dependencies" => GRAPH["dependencies"].transform_values { [] }, "legal_edges" => [%w[TRIAGE DONE]])
  end

  def config
    # Naming a model for INVESTIGATE runs it, so the plan is the contract's graph with no stage skipped.
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => repo, "runs_dir" => File.join(tmp, "runs"), "github_repo" => "example/app",
      "checks" => [[RbConfig.ruby, "-e", "exit 0"]], "spec_command" => [RbConfig.ruby, "{spec}"], "runner" => "scripted",
      "models" => {"investigate" => "haiku"}))
  end
end
