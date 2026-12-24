# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe"
require_relative "../lib/giraffe/steps/desc_sync"

class DescSyncProofTest < Minitest::Test
  HEAD = "a" * 40
  OLD = "b" * 40

  class Context
    attr_reader :artifacts, :run

    def initialize(artifacts, run: nil)
      @artifacts = artifacts
      @run = run
    end
    def clause_ids = %w[c1 c2 c3]

    def artifact_record(_family) = {"candidate_sha" => HEAD}

    def artifact(family) = artifacts.fetch(family) { raise Giraffe::Error, "expected one current #{family}" }
  end

  def verification(head = HEAD, clauses: home_criteria)
    {"candidate_sha" => head, "screenshots" => [{"name" => "home", "sha256" => "c" * 64, "bytes" => 10}],
     "ac_audit" => {"candidate_sha" => head, "missed" => [], "clauses" => clauses}}
  end

  def home_criteria
    [{"clause_id" => "c1", "criterion" => "Shows home", "verdict" => "met", "evidence" => [{"ref" => "home", "note" => "x"}]},
     {"clause_id" => "c2", "criterion" => "Runs\nfast", "verdict" => "met", "evidence" => [{"ref" => "bench", "note" => "x"}]},
     {"clause_id" => "c3", "criterion" => "Is safe", "verdict" => "unmet", "reason" => "no"}]
  end

  def validation(head = HEAD)
    {"candidate_sha" => head, "status" => "passed", "exit_code" => 0}
  end

  def section(artifacts, sources: nil, format: "bullets")
    Giraffe::Steps::DescSync::ProofSection.new(Context.new(artifacts), candidate: HEAD, sources: sources, format: format)
  end

  def test_maps_proof_to_clauses_and_marks_the_rest_missing
    proof = section({"verification" => verification, "validation" => validation})
    # c2 cites "bench", which matches no screenshot, so it has no proof either.
    assert_equal %w[c2 c3], proof.missing
    assert_match(/`c1` Shows home: screenshot home .*validation passed/, proof.text)
    assert_match(/`c3` Is safe: \*\*MISSING PROOF\*\*/, proof.text)
  end

  def test_unmet_or_unproven_criteria_are_never_satisfied
    proof = section({"verification" => verification})
    assert_equal %w[c2 c3], proof.missing
    assert_match(/`c2` Runs fast: \*\*MISSING PROOF\*\*/, proof.text)
  end

  def test_the_step_previews_the_section_without_writing_anything
    run = Struct.new(:workflow).new({"settings" => {"DESC-SYNC" => {"attach_proof" => true, "proof_format" => "checklist"}}})
    context = Context.new({"verification" => verification}, run: run)
    text = Giraffe::Steps::DescSync.new.preview(context)
    assert_match(/- \[x\] `c1` Shows home: screenshot home/, text)
    assert_match(/- \[ \] `c3` Is safe: \*\*MISSING PROOF\*\*/, text)
  end

  def test_evidence_sources_filter_restricts_earlier_step_inputs
    proof = section({"verification" => verification, "validation" => validation}, sources: ["verification"])
    assert_match(/`c1` Shows home: screenshot home/, proof.text)
    refute_includes proof.text, "validation passed"
  end

  def test_browser_only_sources_still_map_passing_demos_via_current_audit
    proof = section(browser_artifacts, sources: ["browser_review"], format: "checklist")
    assert_includes proof.text, "- [x] `c1` Checkout works: demo checkout (passed)"
    refute_includes proof.text, "screenshot"
    refute_includes proof.text, "validation passed"
  end

  def test_a_passed_scenario_proves_the_clause_the_plan_wrote_it_for
    assert_includes planned_proof("passed").text, "demo Pays by card (passed)"
    assert_includes planned_proof("failed").missing, "c1"
  end

  def test_without_an_audit_only_the_scenarios_the_plan_wrote_prove_a_clause
    planned = {"name" => "Pays by card", "outcome_ids" => ["c1"], "status" => "passed"}
    review = {"candidate_sha" => HEAD, "scenarios" => [planned, {"name" => "c2", "status" => "passed"}]}
    proof = section({"browser_review" => review})
    assert_includes proof.text, "`c1`: demo Pays by card (passed)"
    assert_equal %w[c2 c3], proof.missing
  end

  def test_a_passed_scenario_does_not_outweigh_an_audit_that_found_the_clause_unmet
    planned = {"name" => "Is safe", "outcome_ids" => ["c3"], "status" => "passed"}
    proof = section({"verification" => verification, "browser_review" => {"candidate_sha" => HEAD, "scenarios" => [planned]}})
    assert_includes proof.missing, "c3"
  end

  def test_evidence_for_another_head_is_stale
    proof = section({"verification" => verification(OLD), "validation" => validation(OLD)})
    assert_equal %w[c1 c2 c3], proof.missing
    assert_includes proof.text, "Ignored as stale (not for this head): verification, validation."
  end

  private

  def planned_proof(status)
    scenario = {"id" => "B1", "name" => "Pays by card", "outcome_ids" => ["c1"], "status" => status}
    review = {"candidate_sha" => HEAD, "scenarios" => [scenario]}
    section(browser_artifacts.merge("browser_review" => review), sources: ["browser_review"])
  end

  def browser_artifacts
    browser = {"candidate_sha" => HEAD, "scenarios" => [{"name" => "checkout", "status" => "passed"}]}
    {"verification" => verification(clauses: [checkout_ruling]), "browser_review" => browser, "validation" => validation}
  end

  def checkout_ruling
    {"clause_id" => "c1", "criterion" => "Checkout works", "verdict" => "met", "evidence" => [{"ref" => "checkout", "note" => "ok"}]}
  end
end
