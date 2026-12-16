# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe"
require_relative "../lib/giraffe/steps/desc_sync"

class DescSyncProofTest < Minitest::Test
  HEAD = "a" * 40
  OLD = "b" * 40

  class Context
    attr_reader :artifacts

    def initialize(artifacts) = @artifacts = artifacts
    def clause_ids = %w[c1 c2 c3]

    def artifact_record(_family) = {"candidate_sha" => HEAD}

    def artifact(family) = artifacts.fetch(family) { raise Giraffe::Error, "expected one current #{family}" }
  end

  def verification(head = HEAD)
    {"candidate_sha" => head, "screenshots" => [{"name" => "home", "sha256" => "c" * 64, "bytes" => 10}],
     "ac_audit" => {"candidate_sha" => head, "missed" => [], "clauses" => [
       {"clause_id" => "c1", "criterion" => "Shows home", "verdict" => "met", "evidence" => [{"ref" => "home", "note" => "x"}]},
       {"clause_id" => "c2", "criterion" => "Runs\nfast", "verdict" => "met", "evidence" => [{"ref" => "bench", "note" => "x"}]},
       {"clause_id" => "c3", "criterion" => "Is safe", "verdict" => "unmet", "reason" => "no"}
     ]}}
  end

  def section(artifacts) = Giraffe::Steps::DescSync::ProofSection.new(Context.new(artifacts), HEAD)

  def test_maps_proof_to_clauses_and_marks_the_rest_missing
    proof = section("verification" => verification, "validation" => {"candidate_sha" => HEAD, "status" => "passed", "exit_code" => 0})
    # c2 cites "bench", which matches no screenshot, so it has no proof either.
    assert_equal %w[c2 c3], proof.missing
    assert_match(/`c1` Shows home: screenshot home .*validation passed/, proof.text)
    assert_match(/`c3` Is safe: \*\*MISSING PROOF\*\*/, proof.text)
  end

  def test_unmet_or_unproven_criteria_are_never_satisfied
    proof = section("verification" => verification)
    assert_equal %w[c2 c3], proof.missing
    assert_match(/`c2` Runs fast: \*\*MISSING PROOF\*\*/, proof.text)
  end

  def test_the_step_previews_the_section_without_writing_anything
    run = Struct.new(:workflow).new({"settings" => {"DESC-SYNC" => {"attach_proof" => true, "proof_format" => "checklist"}}})
    context = Context.new("verification" => verification)
    context.define_singleton_method(:run) { run }
    text = Giraffe::Steps::DescSync.new.preview(context)
    assert_match(/- \[x\] `c1` Shows home: screenshot home/, text)
    assert_match(/- \[ \] `c3` Is safe: \*\*MISSING PROOF\*\*/, text)
  end

  def test_evidence_sources_filter_restricts_earlier_step_inputs
    proof = Giraffe::Steps::DescSync::ProofSection.new(
      Context.new("verification" => verification, "validation" => {"candidate_sha" => HEAD, "status" => "passed", "exit_code" => 0}),
      HEAD, sources: ["verification"], format: "bullets"
    )
    assert_match(/`c1` Shows home: screenshot home/, proof.text)
    refute_includes proof.text, "validation passed"
  end

  def test_browser_only_sources_still_map_passing_demos_via_current_audit
    audit = {"candidate_sha" => HEAD, "screenshots" => [{"name" => "home", "sha256" => "c" * 64, "bytes" => 10}],
             "ac_audit" => {"candidate_sha" => HEAD, "missed" => [], "clauses" => [
               {"clause_id" => "c1", "criterion" => "Checkout works", "verdict" => "met", "evidence" => [{"ref" => "checkout", "note" => "ok"}]}
             ]}}
    browser = {"candidate_sha" => HEAD, "scenarios" => [{"name" => "checkout", "status" => "passed"}]}
    proof = Giraffe::Steps::DescSync::ProofSection.new(
      Context.new("verification" => audit, "browser_review" => browser, "validation" => {"candidate_sha" => HEAD, "status" => "passed", "exit_code" => 0}),
      HEAD, sources: ["browser_review"], format: "checklist"
    )
    assert_includes proof.text, "- [x] `c1` Checkout works: demo checkout (passed)"
    refute_includes proof.text, "screenshot"
    refute_includes proof.text, "validation passed"
  end

  def test_evidence_for_another_head_is_stale
    proof = section("verification" => verification(OLD), "validation" => {"candidate_sha" => OLD, "status" => "passed", "exit_code" => 0})
    assert_equal %w[c1 c2 c3], proof.missing
    assert_includes proof.text, "Ignored as stale (not for this head): verification, validation."
  end
end
