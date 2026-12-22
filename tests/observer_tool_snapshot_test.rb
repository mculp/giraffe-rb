# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/workflow_library_helpers"
require_relative "support/observer_artifact_fixture"
require_relative "../lib/giraffe/observer"

# The whole read path on a journal: `observe` carries the selection and its listing, `artifact` returns its content.
class ObserverToolSnapshotTest < Minitest::Test
  include WorkflowLibraryFixtures

  Journal = ObserverArtifactFixture::Journal
  OUTPUTS = {"tests" => [{"path" => "test/alpha_test.rb", "reason" => "direct match"}], "fallback" => false,
             "reason" => "selected 1 test path(s)"}.freeze

  def teardown
    FileUtils.remove_entry(runs)
    FileUtils.remove_entry(dir)
  end

  def test_the_snapshot_lists_the_tool_result_and_the_artifact_command_reads_it
    node = selector_node
    listed = node.fetch("artifacts").first

    assert_equal OUTPUTS.merge("role" => "selector", "tool" => "Selector"), node["selector"]
    assert_equal ["tool_result", "verified", true], [listed["family"], listed.dig("integrity", "state"), listed["preview_available"]]
    assert_equal OUTPUTS, content_of(listed)["outputs"]
  end

  private

  def runs = (@runs ||= File.realpath(Dir.mktmpdir("giraffe-tool-snapshot-")))
  def journal = (@journal ||= Journal.new(runs).tap { |created| record_selection(created) })

  def selector_node = Giraffe::Observer.new(runs).read(journal.id).dig("run", "nodes").find { |row| row["id"] == "w-select" }
  def content_of(listed) = Giraffe::Observer::Artifact.new(runs).read(journal.id, artifact_id: listed["artifact_id"]).fetch("content")

  def selector_tool
    {"role" => "selector", "version" => "1", "argv" => ["true"], "inputs" => [], "outputs" => %w[tests fallback reason],
     "capabilities" => {"network" => false, "writes" => false}, "limits" => {"timeout_seconds" => 5, "max_output_bytes" => 1024}}
  end

  def plan
    settings = config.data.merge("workflow_tools" => {"Selector" => selector_tool})
    library = Giraffe::Workflows::Library.new(Giraffe::Config.new(settings, resolved: true))
    node = {"id" => "w-select", "kind" => "tool", "name" => "Select tests", "tool" => "Selector", "inputs" => {}, "after" => [], "before" => "VERIFY"}
    library.validate(form(nodes: [node]))
  end

  def record_selection(created)
    path = File.join(created.directory, "run.state.jsonl")
    state = with_selection(JSON.parse(File.readlines(path).last), directory: created.directory)
    File.write(path, "#{JSON.generate(state)}\n")
  end

  def with_selection(state, directory:)
    config = state["config"].merge("workflow_snapshot" => plan, "workflow_tools" => {"Selector" => selector_tool.except("argv")})
    pinned = state.merge("config" => config, "questions" => [])
    pinned.merge("runtime" => {"workflow_progress" => {"w-select" => attempt(pinned, directory: directory)}})
  end

  def attempt(state, directory:)
    id = SecureRandom.uuid
    progress = Giraffe::Workflows::Progress.new(state: state, graph: {"artifacts" => [], "attempts" => {}, "edges" => []})
    Giraffe::Workflows::ToolStore.store(directory, attempt_id: id, outputs: OUTPUTS)
      .merge("attempt_id" => id, "iteration" => 1, "status" => "completed", "subject" => progress.subject(state.dig("config", "workflow_snapshot", "nodes").first))
  end
end
