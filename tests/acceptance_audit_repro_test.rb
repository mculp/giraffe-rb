# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/errors"
require_relative "../scripts/ac_audit_contract"
require_relative "../lib/giraffe/steps/verify/acceptance_audit"

# AcceptanceAudit hands a harness-verified reproduction to the auditor and records it in the manifest.
class AcceptanceAuditReproTest < Minitest::Test
  CANDIDATE = "abc123"
  REPORT = {
    "status" => "reproduced", "base_sha" => "base", "steps" => ["run it"], "expected" => "passes",
    "observed" => "fails", "code_path" => ["a.rb:1"], "clause_ids" => ["P1"], "rerun" => "ruby a.rb",
    "evidence" => { "command" => "ruby a.rb", "excerpt" => "boom" }
  }.freeze
  RULING = {
    "action" => "choose", "clause_id" => "P1", "alternative_id" => "A", "question_id" => "q1", "attempt_id" => "i1"
  }.freeze
  BRIEF = {
    "ticket" => "T",
    "outcome_register" => {
      "positive_postconditions" => [{ "id" => "P1", "alternatives" => [{ "id" => "A" }, { "id" => "B" }] }],
      "negative_face" => []
    }
  }.freeze

  class FakeGit
    def diff(_worktree, base:) = "diff against #{base}"
  end

  FakeContext = Struct.new(:artifacts, :asked) do
    def clause_ids = ["P1"]
    def worktree = "unused"
    def base_sha = "base"
    def git = FakeGit.new
    def ac_audit_contract = PrGraph::AcAuditContract.new

    def artifact(family)
      value = artifacts.fetch(family) { raise Giraffe::Error, "no #{family}" }
      raise value if value.is_a?(Exception)
      value
    end

    def ask(_name, inputs:)
      self.asked = inputs
      yield({ "clauses" => [{ "clause_id" => "P1", "verdict" => "met", "evidence" => [{ "ref" => "checks", "note" => "green" }] }], "missed" => [] })
    end
  end

  def test_reproduced_report_reaches_auditor_and_manifest
    inputs, content = audit("triage_brief" => BRIEF, "repro_report" => REPORT)
    assert_equal REPORT, inputs["repro_report"]
    assert_equal %w[triage_brief repro_report], content.dig("ac_audit", "inputs")
    validate(content)
  end

  def test_not_applicable_report_is_omitted
    inputs, content = audit("triage_brief" => BRIEF, "repro_report" => { "status" => "not_applicable" })
    refute inputs.key?("repro_report")
    assert_equal ["triage_brief"], content.dig("ac_audit", "inputs")
    validate(content)
  end

  def test_missing_artifact_is_omitted_without_raising
    missing = Giraffe::Error.new("skipped")
    inputs, content = audit("triage_brief" => BRIEF, "repro_report" => missing)
    refute inputs.key?("repro_report")
    assert_equal ["triage_brief"], content.dig("ac_audit", "inputs")
    validate(content)
  end

  def test_reproduced_report_with_rulings_records_all_inputs
    inputs, content = audit("triage_brief" => BRIEF, "repro_report" => REPORT,
                            "investigation_report" => { "scope_rulings" => [RULING] })
    assert_equal REPORT, inputs["repro_report"]
    assert_equal %w[triage_brief repro_report investigation_report], content.dig("ac_audit", "inputs")
    validate(content, scope: [RULING])
  end

  def test_contract_accepts_repro_report_and_older_shapes
    [%w[triage_brief repro_report], %w[triage_brief], %w[triage_brief investigation_report]].each do |names|
      assert validate(content_with(names))
    end
  end

  def test_contract_rejects_plan_and_build_inputs
    %w[implementation_plan build_manifest].each do |foreign|
      error = assert_raises(PrGraph::ContractError) { validate(content_with(["triage_brief", foreign])) }
      assert_includes error.message, "must not read #{foreign}"
    end
  end

  private

  def audit(artifacts)
    context = FakeContext.new(artifacts)
    content = { "checks" => [], "screenshots" => [] }
    Giraffe::Steps::Verify::AcceptanceAudit.new(context).call(content, candidate: CANDIDATE) { |_| nil }
    [context.asked, content]
  end

  def content_with(names)
    clause = { "clause_id" => "P1", "verdict" => "met", "evidence" => [{ "ref" => "checks", "note" => "green" }] }
    { "ac_audit" => { "candidate_sha" => CANDIDATE, "inputs" => names, "clauses" => [clause], "missed" => [] } }
  end

  def validate(content, scope: [])
    PrGraph::AcAuditContract.new.validate_shape!(content, clause_ids: ["P1"], candidate_sha: CANDIDATE, scope: scope)
  end
end
