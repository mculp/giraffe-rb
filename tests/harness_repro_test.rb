# frozen_string_literal: true

require_relative "support/harness_fixture"

class HarnessRegressionSpecContractTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_regression_spec_that_cannot_be_a_file_the_candidate_commits_is_refused
    data, reproduce = read_reproduce
    assert_refused_in_turn("reproduce", data: data, refusals: invalid_specs(reproduce))
  end

  INVALID_SPEC_PATHS = [
    ["test/greeting_test.rb:1", /must be a file path/],
    ["test/a b_test.rb", /must be a file path/],
    ["test/", /must be a file path/],
    ["lib", /not a directory/],
    ["../outside_test.rb", /invalid relative proof path/],
    ["generated/greeting_test.rb", /gitignored/]
  ].freeze

  private def invalid_specs(reproduce)
    INVALID_SPEC_PATHS.map { |path, reason| [reproduce.merge("regression_spec" => path), reason] }
  end

  private def read_reproduce
    data = regression_spec_contract_write_fixture
    reproduce = data["reproduce"][0]
    [data, reproduce]
  end

  private def regression_spec_contract_write_fixture
    FileUtils.mkdir_p(File.join(repo, "lib"))
    File.write(File.join(repo, "lib/x.rb"), "X = 1\n")
    File.write(File.join(repo, ".gitignore"), "generated/\n")
    data = bug_script
  end

  def test_spec_audit_must_cite_a_line_of_a_changed_spec
    data = bug_script
    citing = lambda do |ref|
      regression_spec_contract_copy_fixture(data: data, ref: ref)
    end
    assert_refused_in_turn("spec_audit", data: data, refusals: %w[test/greeting_test.rb:99 test/greeting_test.rb:0 app.rb:1].map(&citing))
  end

  private def regression_spec_contract_copy_fixture(data:, ref:)
    audit = copy(data["spec_audit"][0])
    audit["specs"][0]["ref"] = ref
    [audit, ref.start_with?("app.rb") ? /did not add or change: app\.rb/ : /real changed spec and line/]
  end

  # The last line of a one-line spec is a real line; the one after it is not, and the refusal names the ref it got.
  def test_spec_audit_citing_the_line_after_a_specs_last_is_refused_naming_the_ref
    data = bug_script
    refused = copy(data["spec_audit"][0])
    refused["specs"][0]["ref"] = "test/greeting_test.rb:2"
    assert_resume_asks_again("spec_audit", data: data, refusal: RefusedResponse.new(output: refused, reason: %r{\Aspec audit must cite a real changed spec and line: test/greeting_test\.rb:2\z}))
  end

  # A spec the candidate committed as a link has lines nobody can cite: where the link leads is not the candidate's.
  def test_spec_audit_citing_a_spec_the_candidate_committed_as_a_link_is_refused
    data, entry = read_entry
    data["build"][0] = lambda do |request|
      prepare_request(request: request, entry: entry)
    end
    assert_spec_audit_citing(data)
  end

  private def prepare_request(request:, entry:)
    FileUtils.mkdir_p(File.join(request[:cwd], "test"))
    File.symlink("../app.rb", File.join(request[:cwd], "test/linked_test.rb"))
    entry
  end

  private def read_entry
    data = bug_script
    entry = data["build"][0]
    [data, entry]
  end

  private def assert_spec_audit_citing(data)
    audit = data["spec_audit"][0]
    audit["specs"].unshift(audit["specs"][0].merge("ref" => "test/linked_test.rb:1"))
    data["spec_audit"] = [audit, copy(audit)]
    error = assert_raises(Giraffe::InvalidOutput) { execute(start_bug, data: data) }
    assert_equal "proof file is missing or a symlink: test/linked_test.rb", error.message
  end
end

class HarnessRefusedInputsTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_refused_triage_is_asked_again_on_resume
    refused = triage
    refused["outcome_register"]["negative_face"][0]["id"] = clauses[0]
    assert_resume_asks_again("triage", data: script, refusal: RefusedResponse.new(output: refused, reason: /duplicate id/))
  end

  def test_output_the_schema_refuses_is_asked_again_on_resume
    assert_resume_asks_again("triage", data: script, refusal: RefusedResponse.new(output: {"questions" => [], "summary" => "thin"}, reason: /missing required properties: outcome_register/))
  end

  def test_output_carrying_a_secret_is_asked_again_on_resume
    leaky = triage
    leaky["summary"] = "Found token ghp_#{'a' * 36} in fixtures"
    assert_resume_asks_again("triage", data: script, refusal: RefusedResponse.new(output: leaky, reason: /secret pattern/))
  end

  def test_probe_that_does_not_reproduce_is_asked_again_on_resume
    data = bug_script
    assert_resume_asks_again("reproduce", data: data, refusal: RefusedResponse.new(output: data["reproduce"][0].merge("expected_exit" => 7), reason: /could not reproduce.*expected exit 7.*got exit 1.*wrong greeting/))
  end

  def test_probe_that_exits_as_said_but_prints_something_else_is_asked_again_on_resume
    data = bug_script
    assert_resume_asks_again("reproduce", data: data, refusal: RefusedResponse.new(output: data["reproduce"][0].merge("expected_output" => "something else"), reason: /\Athe harness could not reproduce the reported base behavior: expected exit 1 and output containing something else, got exit 1: wrong greeting\z/))
  end
end

class HarnessReproductionRefusalTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_regression_spec_wrong_in_two_ways_is_refused_for_the_first_of_them
    data, output = prepare_regression_spec_wrong
    # Git ignores what a model leaves in the ignored directory, so the worktree stays as clean as it was made.
    data["investigate"][0] = lambda do |request|
      reproduction_refusal_write_fixture(request: request, output: output)
    end
    assert_regression_spec_wrong(data)
  end

  private def reproduction_refusal_write_fixture(request:, output:)
    FileUtils.mkdir_p(File.join(request[:cwd], "generated"))
    File.write(File.join(request[:cwd], "generated/helper.rb"), "")
    output
  end

  private def prepare_regression_spec_wrong
    data = write_fixture_for_regression_spec_wrong_two
    output = data["investigate"][1]
    [data, output]
  end

  private def write_fixture_for_regression_spec_wrong_two
    FileUtils.mkdir_p(File.join(repo, "a b"))
    File.write(File.join(repo, "a b/helper.rb"), "")
    File.write(File.join(repo, ".gitignore"), "generated/\n")
    data = bug_script
  end

  private def assert_regression_spec_wrong(data)
    reproduce = data["reproduce"][0]
    assert_refused_in_turn("reproduce", data: data, refusals: [
      [reproduce.merge("regression_spec" => "a b"), /\Aregression_spec must be a file path, not a command or filter: a b\z/],
      [reproduce.merge("regression_spec" => "generated"), /\Aregression_spec must be a file path, not a directory: generated\z/]
    ], **investigating)
  end

  def test_probe_cannot_touch_the_worktree
    run = reproduction_refusal_start_bug_run
    assert_probe_cannot_touch(run)
  end

  private def reproduction_refusal_start_bug_run
    data = bug_script
    data["reproduce"][0]["source"] = 'File.write("scratch.txt", "x"); ' + data["reproduce"][0]["source"]
    run = start_bug
    execute(run, data: data)
    run
  end

  private def assert_probe_cannot_touch(run)
    assert_equal "draft_pr", run.state["status"]
    refute File.exist?(File.join(run.directory, "worktree", "scratch.txt"))
  end

  def test_refused_repro_report_is_asked_again_on_resume
    data = bug_script
    assert_resume_asks_again("reproduce", data: data, refusal: RefusedResponse.new(output: data["reproduce"][0].merge("clause_ids" => ["outcome:unknown"]), reason: /unknown outcome clause/))
  end
end

class HarnessReproductionRecoveryTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_reproduced_defect_is_reported_and_the_probe_that_showed_it_is_kept_where_a_resume_finds_it
    data, reproduced, bad = reproduction_recovery_read_reproduced
    runner, run, probe = reproduction_recovery_read_runner(data)
    reproduction_recovery_assert_source(run: run, runner: runner, bad: bad, probe: probe)
    assert_source_for_reproduced_defect_reported_and(reproduced: reproduced, probe: probe, run: run)
    assert_reproduced(reproduced: reproduced, run: run)
  end

  private def reproduction_recovery_read_reproduced
    data = bug_script
    reproduced = data["reproduce"][0]
    bad = reproduced.merge("source" => "# a probe that does not show it\n#{reproduced['source']}", "expected_exit" => 7)
    data["reproduce"] = [bad, copy(bad), reproduced]
    [data, reproduced, bad]
  end

  private def reproduction_recovery_read_runner(data)
    data["build"] = [Giraffe::Error.new("stopped at BUILD")]
    runner = Giraffe::Runners::Scripted.new(data)
    run = start_bug(**investigating)
    probe = File.join(run.directory, "probe/probe.rb")
    [runner, run, probe]
  end

  private def reproduction_recovery_assert_source(run:, runner:, bad:, probe:)
    assert_match(/could not reproduce/, assert_raises(Giraffe::InvalidOutput) { execute(run, data: runner) }.message)
    assert_equal bad["source"], File.read(probe)
    assert_equal "stopped at BUILD", assert_raises(Giraffe::Error) { execute(run, data: runner) }.message
  end

  private def assert_source_for_reproduced_defect_reported_and(reproduced:, probe:, run:)
    assert_equal reproduced["source"], File.read(probe), "the probe written again replaces the one before"
    assert_equal [0o700, 0o600], [File.dirname(probe), probe].map { |path| File.stat(path).mode & 0o777 }
    assert_equal reproduced, run.state.dig("runtime", "reproduction")
  end

  private def assert_reproduced(reproduced:, run:)
    assert_equal reproduced.slice("steps", "expected", "observed", "code_path", "clause_ids").merge(
      "status" => "reproduced", "base_sha" => run.state.dig("runtime", "base_sha"), "rerun" => "test/greeting_test.rb",
      "evidence" => [{"command" => "ruby stored-probe.rb", "excerpt" => "wrong greeting\n"}]), kept_artifact(run, family: "repro_report")
    assert_equal [{"ticket" => ticket, "investigation" => kept_artifact(run, family: "investigation_report"), "outcomes" => clauses,
                   "base_sha" => run.state.dig("runtime", "base_sha"), "probe" => {"language" => "Ruby", "file" => "probe.rb", "run_with" => "ruby"}}] * 3, inputs_of_calls_to("reproduce")
  end

  def test_a_reproduction_reported_before_a_crash_is_finished_without_running_its_probe_again
    runs, runner = read_runs
    resumed = reproduction_recovery_assert_resumed(runner)
    assert_resumed_for_reproduction_reported_crash_finished(resumed: resumed, runner: runner, runs: runs)
  end

  private def read_runs
    data = bug_script
    runs = File.join(tmp, "probe-runs")
    data["reproduce"][0]["source"] = %(File.write(#{runs.inspect}, "x", mode: "a"); #{data['reproduce'][0]['source']})
    runner = Giraffe::Runners::Scripted.new(data)
    [runs, runner]
  end

  private def reproduction_recovery_assert_resumed(runner)
    run = start_bug
    crash_as_attempt_finishes(run, node: "REPRODUCE")
    assert_raises(Crash) { execute(run, data: runner) }
    resumed = Giraffe::Run.load(run.path)
  end

  private def assert_resumed_for_reproduction_reported_crash_finished(resumed:, runner:, runs:)
    execute(resumed, data: runner)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal "x", File.read(runs), "the probe ran once, before the crash"
  end

  def test_a_crash_as_the_reproduction_is_reported_leaves_it_kept_for_the_steps_after
    data, runner, run = read_runner_for_crash_as_reproduction_reported
    assert_reproduce(run: run, runner: runner, data: data)
    assert_equal 1, runner.calls.count { |call| call[:step] == "reproduce" }
  end

  private def read_runner_for_crash_as_reproduction_reported
    data = bug_script
    runner = Giraffe::Runners::Scripted.new(data)
    run = start_bug
    crash_as_artifact_is_put(run, family: "repro_report")
    [data, runner, run]
  end

  private def assert_reproduce(run:, runner:, data:)
    assert_raises(Crash) { execute(run, data: runner) }
    assert_equal data["reproduce"][0], run.state.dig("runtime", "reproduction")
    resumed = Giraffe::Run.load(run.path)
    execute(resumed, data: runner)
    assert_equal "draft_pr", resumed.state["status"]
  end
end

class HarnessRefusedPlanTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_plan_the_repro_contract_refuses_is_not_saved_and_is_asked_again_on_resume
    plans = assert_plans
    assert_plans_for_plan_repro_contract_refuses(plans)
  end

  private def assert_plans
    data = bug_script
    refused = copy(data["plan"][0])
    refused["implementation_plan"]["steps"][0]["evidence"].reject! { |item| item["kind"] == "reproduction" }
    run = assert_resume_asks_again("plan", data: data, refusal: RefusedResponse.new(output: refused, reason: /must cite the repro_report/))
    plans = run.coordinator.snapshot["artifacts"].select { |row| row["family"] == "implementation_plan" }
  end

  private def assert_plans_for_plan_repro_contract_refuses(plans)
    assert_equal 1, plans.length, "only the accepted plan is saved"
    assert_equal "current", plans.first["status"]
  end

  def test_plan_the_outcome_contract_refuses_is_asked_again_on_resume
    data = script
    refused = copy(data["plan"][0])
    refused["test_plan"]["coverage"].pop
    assert_resume_asks_again("plan", data: data, refusal: RefusedResponse.new(output: refused, reason: /constraint:input/))
  end

  def test_audit_that_skips_a_clause_is_asked_again_on_resume
    data = script
    refused = copy(data["audit"][0])
    refused["clauses"].pop
    assert_resume_asks_again("audit", data: data, refusal: RefusedResponse.new(output: refused, reason: /no verdict for clause/))
  end

  def test_spec_audit_that_skips_a_changed_spec_is_asked_again_on_resume
    data = bug_script
    data["build"][0]["writes"]["test/other_test.rb"] = data["build"][0]["writes"]["test/greeting_test.rb"]
    refused = copy(data["spec_audit"][0])
    data["spec_audit"][0]["specs"] << refused["specs"][0].merge("ref" => "test/other_test.rb:1")
    assert_resume_asks_again("spec_audit", data: data, refusal: RefusedResponse.new(output: refused, reason: /no entry for changed spec/))
  end
end

class HarnessRegressionCheckoutTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_whitespace_only_regression_output_still_records_the_run
    run = start_bug_run_for_whitespace_only_regression_output
    regression_checkout_assert_regression(run)
  end

  private def start_bug_run_for_whitespace_only_regression_output
    data = bug_script
    data["build"][0]["writes"]["test/greeting_test.rb"] = %(require_relative "../app"; (puts "  "; exit 1) unless greeting("Ada") == "Hello Ada"\n)
    run = start_bug
    execute(run, data: data)
    run
  end

  private def regression_checkout_assert_regression(run)
    assert_equal "draft_pr", run.state["status"]
    assert_equal "exit 1", verification_of(run).dig("regression", "base", "excerpt")
  end

  def test_regression_candidate_side_runs_from_a_clean_checkout
    data, spec = read_spec
    prepare_spec(data: data, spec: spec)
    regression_checkout_assert_node(data)
  end

  private def read_spec
    File.write(File.join(repo, ".gitignore"), "generated/\n")
    data = bug_script
    spec = data["build"][0]["writes"].delete("test/greeting_test.rb")
    data["reproduce"][0]["regression_spec"] = "checks/greeting_check.rb"
    [data, spec]
  end

  private def prepare_spec(data:, spec:)
    data["build"][0]["writes"]["checks/greeting_check.rb"] = %(require_relative "../generated/helper"; #{spec})
    data["build"] << {"output" => {"questions" => [], "summary" => "Made the check self-contained"}, "writes" => {"checks/greeting_check.rb" => spec}}
    data["review"] << data["review"][0]
    data["audit"] << data["audit"][0]
    data.delete("spec_audit")
  end

  private def regression_checkout_assert_node(data)
    prepare = "require 'fileutils'; FileUtils.mkdir_p('generated'); File.write('generated/helper.rb', ''); load 'checks/greeting_check.rb'"
    run = start(checks: [[RbConfig.ruby, "-e", prepare]], spec_command: [RbConfig.ruby, "{spec}"])
    execute(run, data: data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 2, run.coordinator.snapshot["attempts"].values.count { |attempt| attempt["node"] == "BUILD" }
  end

  def test_spec_needing_ignored_state_goes_red_instead_of_faking_a_kill
    data, spec = read_spec_for_spec_needing_ignored_state
    prepare = read_prepare(data: data, spec: spec)
    assert_node_for_spec_needing_ignored_state(prepare: prepare, data: data)
  end

  private def read_spec_for_spec_needing_ignored_state
    File.write(File.join(repo, ".gitignore"), "generated/\n")
    data = bug_script
    spec = data["build"][0]["writes"]["test/greeting_test.rb"]
    data["build"][0]["writes"]["test/greeting_test.rb"] = %(require_relative "../generated/helper"; #{spec})
    [data, spec]
  end

  private def read_prepare(data:, spec:)
    data["build"] << {"output" => {"questions" => [], "summary" => "Made the spec self-contained"}, "writes" => {"test/greeting_test.rb" => spec}}
    data["review"] << data["review"][0]
    data["audit"] << data["audit"][0]
    data["spec_audit"] << data["spec_audit"][0]
    prepare = "require 'fileutils'; FileUtils.mkdir_p('generated'); File.write('generated/helper.rb', ''); load 'test/greeting_test.rb'"
  end

  private def assert_node_for_spec_needing_ignored_state(prepare:, data:)
    run = start(checks: [[RbConfig.ruby, "-e", prepare]], spec_command: [RbConfig.ruby, "{spec}"])
    execute(run, data: data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 2, run.coordinator.snapshot["attempts"].values.count { |attempt| attempt["node"] == "BUILD" }
    assert_includes runner.calls.select { |call| call[:step] == "build" }.last[:prompt], "clean checkout"
  end
end

class HarnessRegressionEvidenceTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_candidate_missing_its_regression_spec_goes_red_instead_of_stopping_the_run
    data = prepare_candidate_missing_regression
    other = read_other(data)
    run = regression_evidence_copy_fixture(other: other, data: data)
    assert_node_for_candidate_missing_regression_spec(run: run, data: data)
  end

  private def prepare_candidate_missing_regression
    data = bug_script
    spec = data["build"][0]["writes"].delete("test/greeting_test.rb")
    data["build"][0]["writes"]["test/other_test.rb"] = spec
    data["build"] << {"output" => {"questions" => [], "summary" => "Added the regression spec"}, "writes" => {"test/greeting_test.rb" => spec}}
    data
  end

  private def read_other(data)
    data["review"] << data["review"][0]
    data["audit"] << data["audit"][0]
    other = copy(data["spec_audit"][0])
    other["specs"][0]["ref"] = "test/other_test.rb:1"
    other
  end

  private def regression_evidence_copy_fixture(other:, data:)
    both = copy(other)
    both["specs"] << data["spec_audit"][0]["specs"][0]
    data["spec_audit"] = [other, both]
    run = start(checks: [[RbConfig.ruby, "test/other_test.rb"]], spec_command: [RbConfig.ruby, "{spec}"])
  end

  private def assert_node_for_candidate_missing_regression_spec(run:, data:)
    execute(run, data: data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 2, run.coordinator.snapshot["attempts"].values.count { |attempt| attempt["node"] == "BUILD" }
    fix = runner.calls.select { |call| call[:step] == "build" }.last
    assert_includes fix[:prompt], "regression spec"
  end

  def test_bug_path_executes_reproduction_regression_and_real_mutation
    run = assert_bug_path_executes
    proof = assert_regression_for_bug_path_executes_reproduction(run)
    regression_evidence_assert_mutation_proofs(proof: proof, run: run)
  end

  private def assert_bug_path_executes
    data = bug_script
    run = start_bug
    execute(run, data: data)
    assert_equal "draft_pr", run.state["status"]
    run
  end

  private def assert_regression_for_bug_path_executes_reproduction(run)
    record = run.coordinator.snapshot["artifacts"].find { |a| a["family"] == "verification" }
    proof = JSON.parse(File.read(File.join(run.directory, record["content_ref"])))
    assert_equal "fail", proof.dig("regression", "base", "result")
    assert_equal "pass", proof.dig("regression", "candidate", "result")
    proof
  end

  private def regression_evidence_assert_mutation_proofs(proof:, run:)
    assert_equal "fail", proof.dig("spec_audit", "specs", 0, "mutation", "result")
    assert_includes proof.dig("mutation_proofs", 0, "excerpt"), "wrong greeting", "the mutation's command result is kept as evidence"
    assert git.call(File.join(run.directory, "worktree"), "status", "--porcelain").empty?
  end
end

class HarnessSkippedRegressionTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  PASSING_GREETING_SPEC = <<~RUBY
    require "minitest/autorun"
    require_relative "../app"
    class GreetingTest < Minitest::Test
      def test_greeting
        assert_equal "Hello Ada", greeting("Ada")
      end
    end
  RUBY

  SKIPPED_GREETING_SPEC = <<~RUBY
    require "minitest/autorun"
    require_relative "../app"
    class GreetingTest < Minitest::Test
      def test_greeting
        greeting("Ada") == "Hello Ada" ? skip("skipped on candidate") : flunk("wrong greeting")
      end
    end
  RUBY

  def test_skipped_regression_candidate_is_recorded_as_untested_and_rejected
    data = bug_script
    assert_skipped_spec(data: data, skipped_spec: SKIPPED_GREETING_SPEC, real_spec: PASSING_GREETING_SPEC)
  end

  private def assert_skipped_spec(data:, skipped_spec:, real_spec:)
    prepare_skipped_spec(data: data, skipped_spec: skipped_spec, real_spec: real_spec)
    run = assert_skipped_regression_candidate(data)
    verifications = assert_regression_for_skipped_regression_candidate_recorded(run)
    skipped_regression_assert_failures(verifications)
  end

  private def prepare_skipped_spec(data:, skipped_spec:, real_spec:)
    data["build"][0]["writes"]["test/greeting_test.rb"] = skipped_spec
    data["build"] << {"output" => {"questions" => [], "summary" => "Execute regression assertion"},
                      "writes" => {"test/greeting_test.rb" => real_spec}}
    data["review"] << data["review"][0]
    data["audit"] << data["audit"][0]
  end

  private def assert_skipped_regression_candidate(data)
    data["spec_audit"] << copy(data["spec_audit"][0])
    run = start_bug
    execute(run, data: data)
    assert_equal "draft_pr", run.state["status"]
    run
  end

  private def assert_regression_for_skipped_regression_candidate_recorded(run)
    verifications = run.coordinator.snapshot["artifacts"].select { |a| a["family"] == "verification" }
                       .map { |a| JSON.parse(File.read(File.join(run.directory, a["content_ref"]))) }
    assert_equal 2, verifications.length
    assert_equal "fail", verifications[0].dig("regression", "base", "result")
    verifications
  end

  private def skipped_regression_assert_failures(verifications)
    assert_equal "untested", verifications[0].dig("regression", "candidate", "result")
    assert_equal 1, verifications[0]["failures"]
    assert_equal "pass", verifications[1].dig("regression", "candidate", "result")
    assert_equal 0, verifications[1]["failures"]
  end
end
