# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/scratch_node_type"

# One registry answers for every kind of node, and a pinned plan depends only on the types it uses.
class NodeTypesTest < Minitest::Test
  include ScratchNodeType
  Workflows = Giraffe::Workflows
  Invalid = Workflows::Invalid
  # Pinned by every run already under way. Adding a node type must never change it.
  SIGNATURE = "c0044ccc531f14bb330374f34b486decc23bd3955a52e4fba954c6082603b081"

  def test_a_type_is_offered_and_placed_from_its_class_alone
    with_node_type(call: ->(_gate) { "done" }, placement: %w[PUBLISH]) do
      assert_includes catalog.fetch("node_types").map { |type| type["kind"] }, "scratch"
      assert_equal [%w[PUBLISH], {"scratch" => 1}], [catalog.fetch("before")["scratch"], compile(scratch)["node_types"]]
    end
    assert_raises(Invalid) { compile(scratch) }
  end

  def test_a_type_is_validated_from_its_class_alone
    with_node_type(call: ->(_gate) { "done" }, placement: %w[PUBLISH], fields: ["note"]) do
      assert compile(scratch.merge("note" => "a field of this type"))
      [{"before" => "VERIFY"}, {"prompt" => "not a field of this type"}].each { |change| assert_raises(Invalid) { compile(scratch.merge(change)) } }
    end
  end

  def test_adding_a_type_leaves_the_execution_signature_alone
    with_node_type(call: ->(_gate) { "done" }) { assert_equal SIGNATURE, compile(scratch)["contract"] }
    assert_equal SIGNATURE, Workflows::Contract::SIGNATURE
  end

  def test_a_changed_type_refuses_only_the_plans_that_use_it
    check, question = compile(named("check", check: "Check 1")), compile(named("question", prompt: "Ready?"))
    changed = check.merge("node_types" => {"check" => 2})
    assert_equal [true, true, false], [check, question, changed].map { |plan| Workflows::Contract.compatible?(plan) }
    refute Workflows::Contract.compatible?(check.merge("node_types" => {"gone" => 1}))
    assert Workflows::Contract.compatible?(check.except("node_types"))
  end

  def test_core_stages_answer_the_same_questions
    types = Workflows::NodeTypes
    nodes = [named("tool")]
    assert_equal [true, false, true, nil], [types.resolve("VERIFY", nodes: nodes).blocking?, types.resolve("PLAN", nodes: nodes).blocking?, types.resolve("w-tool", nodes: nodes).blocking?, types.resolve("w-none", nodes: nodes)]
    assert_empty types.kinds & Workflows::Contract::STAGES
  end

  private

  def config = @config ||= Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge("checks" => [["true"]], "spec_command" => ["true", "{spec}"], "github_repo" => "example/app", "repo" => Dir.pwd))
  def catalog = Workflows::Contract.catalog(config)
  def scratch = {"id" => "w-scratch", "kind" => "scratch", "name" => "Scratch", "before" => "PUBLISH", "after" => []}
  def named(kind, **fields) = {"id" => "w-#{kind}", "kind" => kind, "name" => kind.capitalize, "before" => "PUBLISH", "after" => []}.merge(fields.transform_keys(&:to_s))

  def compile(*nodes)
    form = Workflows::Compiler::BASE.merge("id" => "mine", "name" => "Mine", "parent" => "default", "scope" => "personal", "version" => 0, "nodes" => nodes, "settings" => {})
    Workflows::Compiler.new(config: config, templates: {"mine" => form}).compile("mine")
  end
end

# What makes an added node's result out of date.
class NodeStalenessTest < Minitest::Test
  Progress = Giraffe::Workflows::Progress
  Contract = Giraffe::Workflows::Contract
  FIRST = {"id" => "w-first", "kind" => "question", "name" => "First", "before" => "PUBLISH", "after" => [], "prompt" => "Ready?"}.freeze
  SECOND = FIRST.merge("id" => "w-second", "name" => "Second", "after" => ["w-first"]).freeze
  LATE = FIRST.merge("id" => "w-late", "name" => "Late", "before" => "DONE").freeze

  def test_a_result_goes_stale_when_the_node_it_waits_for_ran_again
    before, after = %w[a b].map { |id| subject(SECOND, records: {"w-first" => {"attempt_id" => id}}) }
    refute_equal before, after
    assert_equal(*%w[a b].map { |id| subject(FIRST, records: {"w-second" => {"attempt_id" => id}}) })
  end

  def test_a_result_goes_stale_when_a_stage_an_author_drew_an_edge_from_ran_again
    edge = {"dependencies" => dependencies.merge("PUBLISH" => ["w-second", "INVESTIGATE"])}
    refute_equal subject(FIRST, plan: edge, ran: {"INVESTIGATE" => "a"}), subject(FIRST, plan: edge, ran: {"INVESTIGATE" => "b"})
    assert_equal subject(FIRST, ran: {"INVESTIGATE" => "a"}), subject(FIRST, ran: {"INVESTIGATE" => "b"})
  end

  def test_a_node_after_publication_belongs_to_the_candidate_it_judged
    refute_equal subject(LATE, candidate: "a" * 40), subject(LATE, candidate: "b" * 40)
    assert_equal subject(LATE, plan: {"node_types" => nil}, candidate: "a" * 40), subject(LATE, plan: {"node_types" => nil}, candidate: "b" * 40)
  end

  def test_a_plan_pinned_before_node_types_keeps_the_subjects_it_was_pinned_with
    ran = {"VERIFY" => "verify-1"}
    pinned = Contract.digest(["base", "w-second", ["verify-1"], "c" * 40])
    assert_equal pinned, subject(SECOND, plan: {"node_types" => nil}, ran: ran, candidate: "c" * 40, records: {"w-first" => {"attempt_id" => "a"}})
  end

  def test_a_result_counts_only_once_the_coordinator_closed_its_attempt
    assert_equal [false, false, true], [completed?("a", ran: {}), completed?("open"), completed?("a")]
    assert completed?("a", ran: {}, plan: {"node_types" => nil})
  end

  private

  def dependencies = Contract::DEPENDENCIES.merge("w-first" => ["VERIFY"], "w-second" => ["w-first"], "PUBLISH" => ["w-second"], "w-late" => ["DESC-SYNC"], "DONE" => ["w-late"])

  def pinned(changes)
    {"digest" => "base", "nodes" => [FIRST, SECOND, LATE], "steps" => Contract::STAGES, "dependencies" => dependencies, "node_types" => {"question" => 1}}.merge(changes).compact
  end

  # +ran+ maps a node to its attempt, which is closed unless its name is "open".
  def progress(plan: {}, ran: {}, candidate: "c" * 40, records: {})
    attempts = ran.to_h { |node, id| [id, {"node" => node, "state" => id == "open" ? "open" : "closed", "done_seq" => 1, "attempt_id" => id}] }
    graph = {"artifacts" => [{"family" => "build_manifest", "status" => "current", "candidate_sha" => candidate}], "attempts" => attempts, "edges" => []}
    Progress.new(state: {"config" => {"workflow_snapshot" => pinned(plan)}, "runtime" => {"workflow_progress" => records}}, graph: graph)
  end

  def subject(node, **changes) = progress(**changes).subject(node)

  def completed?(id, plan: {}, ran: {"w-first" => id})
    record = {"attempt_id" => id, "status" => "completed", "subject" => subject(FIRST, plan: plan)}
    progress(plan: plan, records: {"w-first" => record}, ran: ran).completed?(FIRST)
  end
end
