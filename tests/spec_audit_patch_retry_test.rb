# frozen_string_literal: true

require_relative "support/harness_fixture"

# A mutation patch that does not apply earns one retry that is told why, however the earlier call failed.
class SpecAuditPatchRetryTest < Minitest::Test # rubocop:disable Metrics/ClassLength
  include HarnessFixture

  def test_a_clean_patch_is_one_call
    run = audit_with([:good])
    assert_equal 1, calls_to("spec_audit").length
    assert_equal "draft_pr", run.state["status"]
  end

  def test_a_patch_that_does_not_apply_is_retried_once_with_the_git_reason
    run = audit_with([:bad, :good])
    assert_equal 2, calls_to("spec_audit").length
    assert_match(/does not apply: .*patch/, refusal_told(calls_to("spec_audit").last))
    assert_equal 1, verification_of(run).fetch("mutation_proofs").length
  end

  def test_two_patches_that_do_not_apply_stop_after_two_calls
    error = assert_raises(Giraffe::PatchRejected) { audit_with([:bad, :bad, :good]) }
    assert_match(/does not apply: .*patch/, error.message)
    assert_equal 2, calls_to("spec_audit").length
  end

  def test_a_patch_refusal_after_a_non_patch_refusal_gets_one_more_call
    run = audit_with([:duplicate, :bad, :good])
    calls = calls_to("spec_audit")
    assert_equal 3, calls.length
    assert_match(/does not apply: .*patch/, refusal_told(calls.last))
    assert_equal "draft_pr", run.state["status"]
  end

  def test_a_patch_refusal_after_a_schema_refusal_gets_one_more_call
    run = audit_with([:schema, :bad, :good])
    calls = calls_to("spec_audit")
    assert_equal 3, calls.length
    assert_match(/does not apply: .*patch/, refusal_told(calls.last))
    assert_equal "draft_pr", run.state["status"]
  end

  def test_a_schema_refusal_then_two_patch_refusals_stops_at_three
    assert_raises(Giraffe::PatchRejected) { audit_with([:schema, :bad, :bad, :good]) }
    assert_equal 3, calls_to("spec_audit").length
  end

  def test_the_extra_call_is_bounded_at_three
    assert_raises(Giraffe::PatchRejected) { audit_with([:duplicate, :bad, :bad, :good]) }
    assert_equal 3, calls_to("spec_audit").length
  end

  def test_non_patch_refusals_earn_no_extra_call
    assert_raises(PrGraph::SpecAuditContract::SpecAuditError) { audit_with([:duplicate, :duplicate, :good]) }
    assert_equal 2, calls_to("spec_audit").length
  end

  def test_a_failing_baseline_earns_no_patch_retry
    with_failing_baseline { assert_raises(Giraffe::Error) { audit_with([:good, :bad, :good]) } }
    assert_equal 1, calls_to("spec_audit").length
  end

  def test_a_kept_patch_refusal_replayed_on_resume_earns_no_extra_call # rubocop:disable Metrics/MethodLength
    run = start_bug
    data = bug_script.tap { |script| script["spec_audit"] = Array.new(2) { {"output" => response(:bad, good: script["spec_audit"].first), "cost_usd" => 0.25} } }
    assert_raises(Giraffe::PatchRejected) { execute(run, data: data) }
    assert_equal 2, calls_to("spec_audit").length
    assert_raises(Giraffe::PatchRejected) { execute(run, data: data) }
    assert_operator calls_to("spec_audit").length, :<=, 3
  end

  def test_every_call_of_the_mixed_case_is_billed
    run = audit_with([:duplicate, :bad, :good])
    assert_in_delta 0.75, Giraffe::CallLedger.new(run).spent
  end

  def test_the_git_reason_is_one_line_of_at_most_three_bounded_segments
    detail = Dir.mktmpdir("giraffe-apply") { |dir| rejected_detail(dir) }
    refute_includes detail, "\n"
    assert_operator detail.split("; ").length, :<=, 3
    assert_operator detail.length, :<=, 300
    assert_match(/patch/, detail)
  end

  private

  UNAPPLIABLE = "diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1,3 +1,3 @@\n nope\n-x\n+y\n gone\n"

  def rejected_detail(dir)
    system("git", "init", "-q", dir)
    File.write(File.join(dir, "a.txt"), "one\n")
    error = assert_raises(Giraffe::PatchRejected) { Giraffe::Repository.new.apply(dir, patch: UNAPPLIABLE) }
    error.message.sub(/\Apatch does not apply:\s*/, "")
  end

  def with_failing_baseline(&block)
    original = Giraffe::MutationRunner.method(:new)
    failing = lambda do |*args, **options|
      original.call(*args, **options).tap { |runner| runner.define_singleton_method(:prove) { |*, **| raise Giraffe::BaselineFailed, "baseline fails" } }
    end
    Giraffe::MutationRunner.stub(:new, failing, &block)
  end

  def refusal_told(call) = JSON.parse(call[:prompt].lines.last)["previous_output_refused_because"].to_s

  def audit_with(kinds)
    data = bug_script
    data["spec_audit"] = kinds.map { |kind| {"output" => response(kind, good: data["spec_audit"].first), "cost_usd" => 0.25} }
    start_bug.tap { |run| execute(run, data: data) }
  end

  def response(kind, good:) # rubocop:disable Metrics/MethodLength
    output = copy(good)
    return output.except("specs") if kind == :schema
    spec = output["specs"].first
    output["specs"] << copy(spec) if kind == :duplicate
    spec["patch"] = MUTATION.sub("Hello", "Howdy") if kind == :bad
    output
  end
end
