# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/workflow_library_helpers"
require_relative "../lib/giraffe/workflows/gate"

# Verifies the PR #57 read-only `custom` node, cross-stage `after` links, and PRE_CUSTOM_SIGNATURE compatibility.
class CustomNodeTest < Minitest::Test
  include WorkflowLibraryFixtures

  def test_custom_node_validates_prompt_and_allowed_stages
    plan = lib.validate(form(nodes: [custom_node("w-custom", before: "INVESTIGATE")]))
    assert_includes plan["steps"], "w-custom"
    assert_equal ["TRIAGE"], plan.dig("dependencies", "w-custom")
    invalid(nodes: [custom_node("w-early", before: "TRIAGE")])
    invalid(nodes: [custom_node("w-empty", before: "PLAN", prompt: "   ")])
  end

  def test_cross_stage_after_links_allow_earlier_stages_and_refuse_later_or_conditional_stages
    nodes = [custom_node("w-a", before: "INVESTIGATE"), custom_node("w-b", before: "PLAN", after: ["w-a"])]
    plan = lib.validate(form(nodes: nodes))
    assert_equal ["w-a"], plan.dig("dependencies", "w-b")
    invalid(nodes: [custom_node("w-a", before: "PLAN", after: ["w-b"]), custom_node("w-b", before: "VERIFY")])
    invalid(nodes: [custom_node("w-a", before: "REVIEW-APP"), custom_node("w-b", before: "DONE", after: ["w-a"])])
  end

  def test_pre_custom_signature_remains_compatible_with_contract
    contract = Giraffe::Workflows::Contract
    refute_equal contract::SIGNATURE, contract::PRE_CUSTOM_SIGNATURE
    assert contract.compatible?({"contract" => contract::PRE_CUSTOM_SIGNATURE, "finish" => "DONE"})
    assert File.file?(File.expand_path("../prompts/custom.md", __dir__))
    assert File.file?(File.expand_path("../schemas/custom.json", __dir__))
  end

  def test_custom_gate_action_runs_read_only_model_call_and_records_summary
    gate = fake_custom_gate("summary" => "Reviewed architecture notes", "questions" => [])
    result = Giraffe::Workflows::NodeTypes.fetch("custom").call(gate)
    assert_equal ["Reviewed architecture notes", true, %w[custom w-custom]], [result, gate.model_started, gate.asked.first(2)]
  end

  private

  def custom_node(id, before:, after: [], prompt: "Summarize the affected interfaces.")
    {"id" => id, "kind" => "custom", "name" => "Custom step", "before" => before, "after" => after, "prompt" => prompt}
  end

  FakeAskContext = Struct.new(:asked, :response) do
    def ask(role, inputs:, unit:)
      asked.replace([role, unit, inputs["instruction"]])
      response
    end
  end

  def fake_custom_gate(response)
    asked = []
    build_fake_gate(FakeAskContext.new(asked, response), asked: asked)
  end

  def build_fake_gate(ctx, asked:)
    Struct.new(:node, :context, :model_started, :asked) do
      def explained = yield
      def begin_model_attempt = (self.model_started = true)
      def note(result) = result
    end.new(custom_node("w-custom", before: "PLAN"), ctx, false, asked)
  end
end
