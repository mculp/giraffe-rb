# frozen_string_literal: true

require "minitest/autorun"
require "securerandom"
require "tmpdir"
require_relative "../lib/giraffe/observer"

class ObserverToolResultTest < Minitest::Test
  Run = Struct.new(:id, :directory, :state, :workflow)
  SECRET = "ghp_#{'a' * 36}".freeze
  HOST_PATH = "/srv/example/private/audit.json"
  ROWS = [{"path" => "test/alpha_test.rb", "reason" => "direct match"}].freeze

  def teardown = FileUtils.remove_entry(root)

  def test_narrowed_selection_reaches_the_node_and_the_artifact
    node, result = project({"tests" => ROWS, "fallback" => false, "reason" => "selected 1 test path(s)"})

    expected = {"tests" => ROWS, "fallback" => false, "reason" => "selected 1 test path(s)"}
    assert_equal expected.merge("role" => "selector", "tool" => "Selector"), node["selector"]
    assert_equal({"tool" => "Selector", "role" => "selector", "outputs" => expected}, result.response["content"])
    assert_equal ["tool_result", "verified", true], listed(node)
  end

  def test_fallback_keeps_its_reason
    node, = project({"tests" => [], "fallback" => true, "reason" => "audit_invalid: the audit file is missing"})

    assert_equal [[], true, "audit_invalid: the audit file is missing"], node["selector"].values_at("tests", "fallback", "reason")
  end

  def test_an_unavailable_selector_reports_its_reason_code
    node, = project({}, extra: {"reason_code" => "selection_unavailable"})

    assert_equal [[], true, "selection_unavailable"], node["selector"].values_at("tests", "fallback", "reason")
  end

  def test_a_generic_tool_keeps_an_empty_ran_list_and_hides_undeclared_fields
    node, result = project({"pass" => true, "ran" => [], "internal" => "kept out"}, role: nil)

    refute node.key?("selector")
    assert_equal({"tool" => "Selector", "outputs" => {"pass" => true, "ran" => []}}, result.response["content"])
    assert result.response["limited"]
  end

  def test_secrets_and_host_paths_are_scrubbed
    node, result = project({"tests" => ROWS, "fallback" => true, "reason" => "#{SECRET} at #{HOST_PATH}"})

    text = JSON.generate([node, result.response])
    refute_includes text, SECRET
    refute_includes text, "/srv/example"
    assert_equal "[REDACTED] at audit.json", node.dig("selector", "reason")
  end

  def test_private_key_material_withholds_the_whole_document
    body = "MIIEvQIBADANBgkqhkiG9w0BAQEFAASCBKcwggSj" * 2
    [["-----BEGIN PRIVATE KEY-----", body], ["[REDACTED]\n#{body}"], ["#{body}\n-----END RSA PRIVATE KEY-----"]].each do |errors|
      node, result = project({"pass" => false, "errors" => errors})

      assert_equal [["tool_result", "verified", false], nil, "artifact_private"], [listed(node), result.response, result.refusal]
    end
  end

  def test_offloaded_outputs_are_bounded_and_a_tampered_file_is_not_shown
    rows = Array.new(400) { |index| {"path" => "test/#{index}_test.rb", "reason" => "changed " * 10} }
    node, result, run = project({"tests" => rows, "fallback" => false, "reason" => "many"})

    assert_equal [24, {"outputs.tests" => 400}], [node.dig("selector", "tests").size, result.response["truncated"]]
    File.write(File.join(root, "tool_outputs", "#{result.id}.json"), "{}")
    assert_equal ["tool_result", "unavailable", false], listed(annotate(run))
  end

  def test_a_run_without_stored_outputs_is_unchanged
    run = build_run({"attempt_id" => SecureRandom.uuid}, role: "selector")

    assert_equal row, annotate(run)
    assert_nil Giraffe::Observer::ToolResults.new(run).find(SecureRandom.uuid)
  end

  private

  def root = (@root ||= File.realpath(Dir.mktmpdir("giraffe-tool-result-")))

  def row = {"id" => "w-select", "artifacts" => [], "report" => {"tool" => "Selector"}}
  def annotate(run) = Giraffe::Observer::ToolResults.new(run).annotate([row]).first
  def listed(node) = node["artifacts"].first.values_at("family", "integrity", "preview_available").then { |f, i, p| [f, i["state"], p] }

  def project(outputs, role: "selector", extra: {})
    id = SecureRandom.uuid
    stored = Giraffe::Workflows::ToolStore.store(root, attempt_id: id, outputs: outputs)
    run = build_run(stored.merge(extra, "attempt_id" => id), role: role)
    [annotate(run), Giraffe::Observer::ToolResults.new(run).find(id), run]
  end

  def build_run(record, role:)
    state = {"config" => {"workflow_tools" => {"Selector" => {"role" => role}.compact}},
             "runtime" => {"workflow_progress" => {"w-select" => record}}}
    Run.new(SecureRandom.uuid, root, state, {"nodes" => [{"id" => "w-select", "kind" => "tool", "tool" => "Selector"}]})
  end
end
