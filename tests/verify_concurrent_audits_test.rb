# frozen_string_literal: true

require_relative "support/harness_fixture"
require_relative "support/concurrent_audits_fixture"

# VERIFY through the real Claude runner and real subprocesses, with a stand-in claude command that fixes which audit
# finishes first.
class VerifyConcurrentAuditsTest < Minitest::Test
  include HarnessFixture
  include ConcurrentAuditsFixture

  AUDIT_LAST = {"audit" => {"after" => %w[spec_audit end]}}.freeze
  SPEC_AUDIT_LAST = {"spec_audit" => {"after" => %w[audit end]}}.freeze
  # Each waits for the other to start, which only calls that overlap can satisfy before the stand-in's deadline.
  OVERLAPPING = {"audit" => {"after" => %w[spec_audit start]}, "spec_audit" => {"after" => %w[audit start]}}.freeze

  def test_the_two_audits_overlap
    run = verify(OVERLAPPING)
    assert_equal "verified", run.state["status"]
    assert_operator at("audit", event: "start"), :<, at("spec_audit", event: "end")
    assert_operator at("spec_audit", event: "start"), :<, at("audit", event: "end")
    assert_operator at("audit", event: "end") - at("audit", event: "start"), :<, 15, "the overlap was real, not the deadline"
  end

  def test_the_artifact_is_the_same_whichever_audit_finishes_first_and_when_asked_in_turn
    first, second = [AUDIT_LAST, SPEC_AUDIT_LAST].map { |order| comparable(verify(order)) }
    assert_equal first, second
    assert_equal comparable(in_turn), first
  end

  def test_an_unmet_clause_leaves_the_same_artifact_whichever_audit_finishes_first
    proofs = [AUDIT_LAST, SPEC_AUDIT_LAST].map { |order| comparable(verify(order, audit: unmet)) }
    assert_equal(*proofs)
    refute proofs.first.key?("spec_audit")
    assert_includes proofs.first["reason"], "ac_audit found unmet criteria"
    assert_empty mutation_runs, "no mutation is proved for a candidate the acceptance audit rejects"
  end

  def test_an_audit_nobody_needed_is_billed_what_it_cost
    run = verify(SPEC_AUDIT_LAST, audit: unmet)
    assert_equal [{"state" => "finished", "charge" => 0.1}], charges(run, role: "spec_audit")
  end

  def test_mutations_run_in_their_own_checkouts_after_both_audits_end
    run = verify(OVERLAPPING)
    refute_empty mutation_runs
    refute_includes mutation_runs.map { |row| row[:tree] }, worktree_of(run)
    assert_operator mutation_runs.map { |row| row[:at] }.min, :>, [at("audit", event: "end"), at("spec_audit", event: "end")].max
  end

  def test_a_failed_check_starts_neither_audit
    run = verify({}, verify_checks: [[RbConfig.ruby, "-e", "exit 1"]])
    assert_equal "Executable verification failed", verification_of(run)["reason"]
    assert_empty events.select { |row| row["role"].end_with?("audit") }
  end

  def test_a_fatal_acceptance_audit_stops_the_other_and_leaves_no_process
    error = assert_raises(Giraffe::Error) { verify({"audit" => {"after" => %w[spec_audit start], "error" => "overloaded"}, "spec_audit" => {"sleep" => 60}}) }
    assert_match(/overloaded/, error.message)
    assert_stopped("spec_audit")
    assert_equal ["interrupted"], calls(reloaded, role: "spec_audit").map { |call| call["ended"] }
  end

  def test_a_fatal_spec_audit_is_raised_only_once_the_acceptance_audit_has_passed
    order = {"audit" => {"after" => %w[spec_audit end]}, "spec_audit" => {"error" => "overloaded"}}
    assert_match(/overloaded/, assert_raises(Giraffe::Error) { verify(order) }.message)
    assert_equal ["finished"], charges(reloaded, role: "audit").map { |call| call["state"] }
    assert_includes verification_of(verify(order, audit: unmet))["reason"], "ac_audit found unmet criteria"
  end

  def test_cancelling_the_run_ends_both_audits
    run = verify({"audit" => {"sleep" => 60}, "spec_audit" => {"sleep" => 60}}) { |started| Giraffe::Run.load(started.path).cancel }
    assert_equal "cancelled", run.state["status"]
    %w[audit spec_audit].each { |role| assert_stopped(role) }
  end

  def test_an_unverifiable_clause_parks_as_the_last_write_after_billing_the_other_audit
    run = verify(SPEC_AUDIT_LAST, audit: ruled("unverifiable"))
    rows = Giraffe::LocalStore.read_states(run.path)
    assert_equal "waiting_for_answers", rows.last["status"]
    assert_equal ["finished"], charges(run, role: "spec_audit").map { |call| call["state"] }
    refute_equal "waiting_for_answers", rows[-2]["status"]
  end

  private

  def charges(run, role:) = calls(run, role: role).map { |call| call.slice("state", "charge") }

  # Commits differ between runs, and with them every SHA and checkout path.
  def comparable(run)
    JSON.parse(JSON.generate(verification_of(run)).gsub(/\b\h{40}\b/, "<sha>").gsub(%r{[^"\s]*giraffe-proof-[^/"\s]+}, "<tree>"))
  end

  def assert_stopped(role)
    pid = events.find { |row| row["role"] == role }.fetch("pid")
    assert_raises(Errno::ESRCH, "#{role} is still running") { Process.kill(0, pid) }
  end
end
