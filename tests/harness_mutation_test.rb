# frozen_string_literal: true

require_relative "support/harness_fixture"

class HarnessSpecAuditEvidenceTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  # The spec prints how it was run, so the evidence shows which form of the command each proof used.
  def test_a_mutation_is_proved_by_the_spec_at_its_line_and_the_regression_by_the_whole_file
    data, run = spec_audit_evidence_start_bug_run
    proof = spec_audit_evidence_assert_mutation_proofs(run: run, data: data)
    spec_audit_evidence_assert_regression(proof)
  end

  private def spec_audit_evidence_start_bug_run
    data = bug_script
    spec = data["build"][0]["writes"]["test/greeting_test.rb"]
    data["build"][0]["writes"]["test/greeting_test.rb"] = %(puts "argv=\#{ARGV.join(',')}"\n) + spec
    run = start_bug(spec_command: [RbConfig.ruby, "{spec}", "--line={line}"])
    [data, run]
  end

  private def spec_audit_evidence_assert_mutation_proofs(run:, data:)
    execute(run, data: data)
    assert_equal "draft_pr", run.state["status"]
    proof = verification_of(run)
    assert_equal [RbConfig.ruby, "test/greeting_test.rb", "--line=1"], proof.dig("mutation_proofs", 0, "command")
    proof
  end

  private def spec_audit_evidence_assert_regression(proof)
    assert_equal "argv=--line=1\nwrong greeting\n", proof.dig("mutation_proofs", 0, "excerpt")
    assert_equal "argv=\nwrong greeting\n", proof.dig("regression", "base", "excerpt")
    assert_equal "argv=\n", proof.dig("regression", "candidate", "excerpt")
  end

  # The model is told which specs changed and may only read; what the audit records is the evidence a draft keeps.
  def test_the_spec_audit_is_asked_about_the_changed_specs_and_records_the_mutation_it_proved
    run = start_bug_run_for_spec_audit_asked_about
    inputs = assert_inputs(run)
    proof = spec_audit_evidence_assert_diff(inputs: inputs, run: run)
    assert_mutation_proofs_for_spec_audit_asked_about(proof: proof, run: run)
  end

  private def start_bug_run_for_spec_audit_asked_about
    data = bug_script
    data["spec_audit"][0]["specs"][0]["classes"] = ["passes_without_change"]
    run = start_bug
    execute(run, data: data)
    run
  end

  private def assert_inputs(run)
    asked = calls_to("spec_audit")
    assert_equal 1, asked.length
    refute asked.first[:writable]
    assert_equal File.join(run.directory, "worktree"), asked.first[:cwd]
    inputs = JSON.parse(asked.first[:prompt].lines.last).fetch("inputs")
  end

  private def spec_audit_evidence_assert_diff(inputs:, run:)
    assert_equal %w[ticket test_plan diff changed_specs production_files], inputs.keys
    assert_equal [["test/greeting_test.rb"], ["app.rb"]], inputs.values_at("changed_specs", "production_files")
    assert_equal clauses, inputs["test_plan"]["coverage"].map { |row| row["outcome_id"] }
    assert_includes inputs["diff"], "+++ b/test/greeting_test.rb"
    verification_of(run)
  end

  private def assert_mutation_proofs_for_spec_audit_asked_about(proof:, run:)
    assert_equal %w[candidate_sha checks ac_audit screens spec_audit mutation_proofs regression failures reason], proof.keys
    assert_recorded_spec_audit(proof, run: run, specs: [{"ref" => "test/greeting_test.rb:1", "behavior" => "Requested greeting keeps the name", "classes" => [],
                                             "mutation" => {"change" => MUTATION, "result" => "fail"}}])
    assert_equal %w[command label exit_code excerpt result ref], proof["mutation_proofs"].first.keys
    assert_equal [[RbConfig.ruby, "test/greeting_test.rb"], 1, "test/greeting_test.rb:1"], proof["mutation_proofs"].first.values_at("command", "exit_code", "ref")
  end
end

class HarnessPerSpecProofTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  # A candidate that changes no spec owes no audit, and the record says so rather than leaving the section out.
  def test_a_candidate_that_changes_no_spec_is_audited_for_none_and_proves_nothing
    run, proof = per_spec_proof_assert_proof
    assert_mutation_proofs_for_candidate_changes_no_spec(proof: proof, run: run)
  end

  private def per_spec_proof_assert_proof
    run = start
    execute(run)
    assert_empty calls_to("spec_audit")
    proof = verification_of(run)
    [run, proof]
  end

  private def assert_mutation_proofs_for_candidate_changes_no_spec(proof:, run:)
    assert_equal %w[candidate_sha checks ac_audit screens spec_audit mutation_proofs failures reason], proof.keys
    assert_recorded_spec_audit(proof, run: run, specs: [])
    assert_equal [], proof["mutation_proofs"]
  end

  # One spec pins the greeting and one does not: the survivor is the one the evidence and the red reason name.
  def test_each_proof_is_reported_for_the_spec_it_was_run_for
    data = prepare_each_proof_reported
    run = per_spec_proof_copy_fixture(data)
    red = per_spec_proof_assert_mutation(run: run, data: data)
    assert_command(red: red, run: run)
  end

  private def prepare_each_proof_reported
    data = bug_script
    pinning = data["build"][0]["writes"]["test/greeting_test.rb"]
    data["build"][0]["writes"]["test/other_test.rb"] = "exit 0\n"
    with_fix_rounds(data, count: 1, writes: {"test/other_test.rb" => pinning})
    data
  end

  private def per_spec_proof_copy_fixture(data)
    both = copy(data["spec_audit"][0])
    both["specs"] << both["specs"][0].merge("ref" => "test/other_test.rb:1")
    data["spec_audit"] = [both, both]
    run = start_bug
  end

  private def per_spec_proof_assert_mutation(run:, data:)
    execute(run, data: data)
    assert_equal "draft_pr", run.state["status"]
    red = run.state.dig("runtime", "verification_feedback")
    assert_equal [%w[test/greeting_test.rb:1 fail], %w[test/other_test.rb:1 pass]], red.dig("spec_audit", "specs").map { |spec| [spec["ref"], spec.dig("mutation", "result")] }
    red
  end

  private def assert_command(red:, run:)
    assert_match %r{test/other_test\.rb:1 \(passes_without_change\)}, red["reason"]
    refute_includes red["reason"], "greeting_test"
    green = verification_of(run)
    assert_equal [%w[test/greeting_test.rb:1 fail], %w[test/other_test.rb:1 fail]], green.dig("spec_audit", "specs").map { |spec| [spec["ref"], spec.dig("mutation", "result")] }
    assert_equal [[RbConfig.ruby, "test/greeting_test.rb"], [RbConfig.ruby, "test/other_test.rb"]], green["mutation_proofs"].map { |row| row["command"] }
  end
end

class HarnessSpecAuditProposalTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_spec_audit_that_fails_coverage_runs_no_mutation_proof
    assert_recorder(recorder: UnusedMutationMachine, calls: [])
  end

  class UnusedMutationMachine
    def initialize(calls) = @calls = calls

    def method_missing(name, *)
      calls << name
      raise "mutation machinery used: #{name}"
    end

    def respond_to_missing?(*) = true

    private

    attr_reader :calls
  end

  private def assert_recorder(recorder:, calls:)
    context = spec_audit_proposal_read_context(recorder: recorder, calls: calls)
    error = spec_audit_proposal_assert_error(context)
    assert_error_for_spec_audit_fails_coverage(error: error, calls: calls)
  end

  private def spec_audit_proposal_read_context(recorder:, calls:)
    git = recorder.new(calls)
    git.define_singleton_method(:diff) { |*, **| "candidate diff" }
    context = Struct.new(:base_sha, :spec_audit_contract, :worktree, :git, :checks, :run)
                    .new(SHA_B, PrGraph::SpecAuditContract.new, "/nowhere", git, recorder.new(calls), recorder.new(calls))
  end

  private def spec_audit_proposal_assert_error(context)
    proposal = spec_proposal("spec/a_spec.rb:3")
    context.define_singleton_method(:artifact) { |_family| {} }
    context.define_singleton_method(:ask) { |_role, inputs:, &accept| accept.call("specs" => [proposal]) }
    audit = Giraffe::Steps::Verify::SpecAudit.new(context, candidate: SHA_A, changed_paths: ->(*, **) { %w[spec/a_spec.rb spec/b_spec.rb] })
    error = assert_raises(PrGraph::SpecAuditContract::SpecAuditError) { audit.call }
  end

  private def assert_error_for_spec_audit_fails_coverage(error:, calls:)
    assert_match(/no entry for changed spec file\(s\): spec\/b_spec\.rb/, error.message)
    assert_empty calls, "no mutation proof may touch the checkout or run a command"
  end

  def test_proposal_check_refuses_a_foreign_ref_before_any_proof
    error = proposal_error([spec_proposal("spec/a_spec.rb:1"), spec_proposal("spec/b_spec.rb:1"), spec_proposal("app.rb:1")])
    assert_match(/did not add or change: app\.rb/, error.message)
  end

  def test_proposal_check_refuses_a_missing_changed_spec_before_any_proof
    assert_match(/no entry for changed spec file\(s\): spec\/b_spec\.rb/, proposal_error([spec_proposal("spec/a_spec.rb:1")]).message)
  end

  def test_proposal_check_refuses_a_duplicate_ref_before_any_proof
    error = proposal_error([spec_proposal("spec/a_spec.rb:1"), spec_proposal("spec/a_spec.rb:1"), spec_proposal("spec/b_spec.rb:1")])
    assert_match(/spec\/a_spec\.rb:1 more than once; give each path:line one entry/, error.message)
  end

  def test_proposal_check_refuses_a_blank_patch_before_any_proof
    error = proposal_error([spec_proposal("spec/a_spec.rb:1", patch: "  \n"), spec_proposal("spec/b_spec.rb:1")])
    assert_match(/patch must be non-empty text/, error.message)
  end

  def test_proposal_check_accepts_a_covering_proposal_without_any_mutation_result
    specs = [spec_proposal("spec/a_spec.rb:1"), spec_proposal("spec/b_spec.rb:2")]
    refs = PrGraph::SpecAuditContract.new.validate_proposal!(specs, candidate_sha: SHA_A, base_sha: SHA_B, spec_paths: %w[spec/a_spec.rb spec/b_spec.rb])
    assert_equal %w[spec/a_spec.rb:1 spec/b_spec.rb:2], refs
  end
end

class HarnessMutationRefusalTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_mutation_patch_that_does_not_apply_is_asked_again_on_resume
    assert_mutation_refused(MUTATION.sub("Hello", "Howdy"), reason: /does not apply/)
  end

  def test_corrupt_mutation_identifies_the_failed_example_on_resume
    data, audit = read_audit
    mutation_refusal_assert_audit(audit: audit, data: data)
  end

  private def read_audit
    data = bug_script
    data["build"][0]["writes"]["test/greeting_test.rb"] += "abort unless greeting('Lin') == 'Hello Lin'\n"
    audit = data["spec_audit"].first
    audit["specs"] << audit["specs"].first.merge("ref" => "test/greeting_test.rb:2", "behavior" => "Also greets Lin")
    [data, audit]
  end

  private def mutation_refusal_assert_audit(audit:, data:)
    bad = copy(audit)
    bad["specs"].last["patch"] = MUTATION.sub("@@ -1 +1 @@", "@@ -1,3 +1,3 @@")
    reason = %r{test/greeting_test\.rb:2.*does not apply.*hunk}i
    assert_resume_asks_again("spec_audit", data: data, refusal: RefusedResponse.new(output: bad, reason: reason))
  end

  def test_mutation_that_changes_nothing_is_asked_again_on_resume
    assert_mutation_refused(MUTATION.sub("hello", "Hello"), reason: /changed nothing/)
  end

  def test_mutation_cannot_add_a_gitignored_source_file
    File.write(File.join(repo, ".gitignore"), "generated/\n")
    assert_mutation_refused(MUTATION + new_file_patch("generated/boom.rb"))
  end

  def test_mutation_cannot_change_an_existing_spec
    line = 'require_relative "../app"; abort "wrong greeting" unless greeting("Ada") == "Hello Ada"'
    assert_mutation_refused("diff --git a/test/greeting_test.rb b/test/greeting_test.rb\n--- a/test/greeting_test.rb\n+++ b/test/greeting_test.rb\n@@ -1 +1 @@\n-#{line}\n+abort 'boom'\n")
  end

  def test_mutation_cannot_rename_a_spec_onto_production_source
    source = 'def greeting(name); "Hello " + name; end'
    assert_mutation_refused("diff --git a/app.rb b/app.rb\ndeleted file mode 100644\n--- a/app.rb\n+++ /dev/null\n@@ -1 +0,0 @@\n-#{source}\n" \
                            "diff --git a/test/greeting_test.rb b/app.rb\nsimilarity index 100%\nrename from test/greeting_test.rb\nrename to app.rb\n")
  end

  PRODUCTION_PATHS = %w[app.rb lib/a/b.rb src/x.ts pkg/main.go src/Main.java lib/latest.py app/models/lab_test.rb src/ABTest.java src/app.config.ts
       app/views/a.erb src/App.vue src/Contest.java lib/tasks/a.rake app/views/a.html.haml app/views/a.slim src/a.mjs src/a.cts src/A.svelte
       src/A.kt src/A.swift src/a.php lib/a.heex app/views/api/w.json.jbuilder app/views/a.rabl app/views/a.xml.builder src/app/a.component.html
       views/a.ejs views/a.hbs views/a.liquid scripts/deploy.sh scripts/foo_spec.rb lib/foo_spec.rb scripts/run_minitest_spec.rb].freeze
  NON_PRODUCTION_PATHS = %w[.hidden.rb lib/.hidden.rb notes.txt Gemfile spec/a_spec.rb test/a_test.rb src/a.spec.ts test/support/boom.rb tests/conftest.py
       conftest.py spec_helper.rb test_helper.rb __tests__/x.js config/environments/test.rb jest.config.js pkg/x_test.go lib/x_test.py
       test_x.py src/FooTest.java web/jest.config.js packages/a/vitest.config.ts jest.config.ts vite.config.ts src/foo_test.ts
       Tests/AppTests/FooTests.swift Tests/AppTests/Helpers.swift src/x.test.mjs src/FooTests.java config/locales/en.yml bin/tool app/assets/a.scss].freeze

  def test_only_production_source_can_be_mutated
    PRODUCTION_PATHS.each { |path| assert_production_path(path) }
    NON_PRODUCTION_PATHS.each { |path| refute_production_path(path) }
  end

  private def assert_production_path(path)
    assert PrGraph::SpecAuditContract.production_source?(path), "#{path} is production source"
  end

  private def refute_production_path(path)
    refute PrGraph::SpecAuditContract.production_source?(path), "#{path} is not production source"
  end
end

class HarnessMutationIsolationTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_mutation_runner_runs_a_command_unmutated_once_and_each_mutation_in_its_own_checkout
    checks, runner = mutation_isolation_assert_exit_code
    assert_exit_code_for_mutation_runner_runs_command(runner: runner, checks: checks)
  end

  private def mutation_isolation_assert_exit_code
    checks = ScriptedChecks.new(0, 1, 1, 0, 1)
    runner = mutation_runner(checks)
    assert_equal 1, runner.prove(app_patch("puts 'one'"), command: ["spec-a"])["exit_code"]
    assert_equal 1, runner.prove(app_patch("puts 'two'"), command: ["spec-a"])["exit_code"]
    [checks, runner]
  end

  private def assert_exit_code_for_mutation_runner_runs_command(runner:, checks:)
    assert_equal 1, runner.prove(app_patch("puts 'three'"), command: ["spec-b"])["exit_code"]
    trees, sources, commands = checks.runs.transpose
    assert_equal [["spec-a"], ["spec-a"], ["spec-a"], ["spec-b"], ["spec-b"]], commands
    assert_equal ["puts 'base'\n", "puts 'one'\n", "puts 'two'\n", "puts 'base'\n", "puts 'three'\n"], sources
    assert_equal trees.uniq, trees, "a mutation never runs where an earlier run left anything behind"
  end

  def test_mutation_runner_blames_the_candidate_when_a_spec_fails_unmutated
    checks = ScriptedChecks.new(1)
    error = assert_raises(Giraffe::BaselineFailed) { mutation_runner(checks).prove(app_patch("puts 'one'"), command: ["spec-a"]) }
    assert_match(/spec-a fails from a clean checkout.*ran/, error.message)
    assert_equal 1, checks.runs.length, "a failing baseline never runs the mutation"
  end

  def test_mutation_runner_treats_skips_as_untested_on_either_side
    runner = mutation_isolation_read_runner
    [true, false].each do |skip_baseline|
      assert_baseline_skipped(skip_baseline: skip_baseline, runner: runner)
    end
  end

  def test_mutation_runner_treats_zero_tests_as_skipped_on_either_side
    runner = mutation_isolation_read_runner
    [true, false].each do |zero_baseline|
      assert_zero_tests_skipped(zero_baseline: zero_baseline, runner: runner)
    end
  end

  private def assert_zero_tests_skipped(zero_baseline:, runner:)
    code = "zero = File.read('app.rb').include?('base') == #{zero_baseline}; " \
           'puts "#{zero ? 0 : 1} runs, 0 assertions, 0 failures, 0 errors, 0 skips"'
    proof = runner.prove(app_patch("puts 'one'"), command: [RbConfig.ruby, "-e", code])
    assert_equal "skipped", proof.fetch("result")
    assert_equal zero_baseline, proof.fetch("baseline_skipped", false)
  end

  private def assert_baseline_skipped(skip_baseline:, runner:)
    code = "skip = File.read('app.rb').include?('base') == #{skip_baseline}; " \
           'puts "1 runs, 0 assertions, 0 failures, 0 errors, #{skip ? 1 : 0} skips"'
    proof = runner.prove(app_patch("puts 'one'"), command: [RbConfig.ruby, "-e", code])
    assert_equal "skipped", proof.fetch("result")
    assert_equal skip_baseline, proof.fetch("baseline_skipped", false)
  end

  private def mutation_isolation_read_runner
    checks = Giraffe::Checks.new(config, command: command)
    runner = mutation_runner(checks)
  end
end

class HarnessMutationPolicyTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_mutation_runner_asks_the_injected_policy_what_counts_as_production
    checks = ScriptedChecks.new(0)
    runner = mutation_runner(checks, production: ->(_path) { false })
    error = assert_raises(Giraffe::InvalidOutput) { runner.prove(app_patch("puts 'one'"), command: ["spec-a"]) }
    assert_match(/existing production source only: app\.rb/, error.message)
    assert_equal ["puts 'base'\n"], checks.runs.map { |_tree, source, _command| source }, "a refused patch never runs"
  end

  def test_mutation_runner_refuses_a_new_file_before_running_anything
    checks = ScriptedChecks.new
    error = assert_raises(Giraffe::InvalidOutput) { mutation_runner(checks).prove(new_file_patch("lib/new.rb"), command: ["spec-a"]) }
    assert_match(/existing production source only: lib\/new\.rb/, error.message)
    assert_empty checks.runs
  end

  MUTATION_FIXTURE_FILES = {
      "bin/giraffe" => "#!/usr/bin/env ruby\nputs 'base'\n",
      "exe/helper" => "#!/bin/sh\necho base\n",
      "bin/data" => "plain text\n",
      "tests/x_test.rb" => "# test\n",
      ".github/workflows/test.yml" => "name: ci\n"
    }.freeze

  REFUSED_PATCHES = [
      ["tests/x_test.rb", "diff --git a/tests/x_test.rb b/tests/x_test.rb\n--- a/tests/x_test.rb\n+++ b/tests/x_test.rb\n@@ -1 +1 @@\n-# test\n+# mutated test\n"],
      [".github/workflows/test.yml", "diff --git a/.github/workflows/test.yml b/.github/workflows/test.yml\n--- a/.github/workflows/test.yml\n+++ b/.github/workflows/test.yml\n@@ -1 +1 @@\n-name: ci\n+name: mutated\n"],
      ["bin/data", "diff --git a/bin/data b/bin/data\n--- a/bin/data\n+++ b/bin/data\n@@ -1 +1 @@\n-plain text\n+changed text\n"],
      ["bin/data", "diff --git a/bin/data b/bin/data\n--- a/bin/data\n+++ b/bin/data\n@@ -1 +1,2 @@\n+#!/usr/bin/env ruby\n plain text\n"],
      ["bin/scratch", "diff --git a/bin/scratch b/bin/scratch\n--- a/bin/scratch\n+++ b/bin/scratch\n@@ -1,2 +1,2 @@\n #!/usr/bin/env ruby\n-puts 'x'\n+puts 'y'\n"]
    ].freeze

  def test_mutation_runner_accepts_tracked_extensionless_executables_in_bin_and_exe
    assert PrGraph::SpecAuditContract.production_source?("bin/giraffe", root: ROOT)
    MUTATION_FIXTURE_FILES.each { |rel, body| mutation_policy_write_fixture(rel: rel, body: body) }
    runner = assert_runner_for_mutation_runner_accepts_tracked
    REFUSED_PATCHES.each { |path, patch| assert_rejected_patch(runner, path: path, patch: patch) }
  end

  private def assert_rejected_patch(runner, path:, patch:)
    error = assert_raises(Giraffe::InvalidOutput) { runner.prove(patch, command: ["spec-a"]) }
    assert_match(/existing production source only: #{Regexp.escape(path)}/, error.message)
  end

  private def mutation_policy_write_fixture(rel:, body:)
    full = File.join(repo, rel)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, body)
  end

  private def assert_runner_for_mutation_runner_accepts_tracked
    runner = read_runner_for_mutation_runner_accepts_tracked
    assert_exit_code_for_mutation_runner_accepts_tracked(runner)
    runner
  end

  private def read_runner_for_mutation_runner_accepts_tracked
    git.commit(repo, message: "add executables and non-production files")
    File.write(File.join(repo, "bin/scratch"), "#!/usr/bin/env ruby\nputs 'x'\n")

    checks = ScriptedChecks.new(0, 1, 1)
    runner = mutation_runner(checks)
  end

  private def assert_exit_code_for_mutation_runner_accepts_tracked(runner)
    bin_patch = "diff --git a/bin/giraffe b/bin/giraffe\n--- a/bin/giraffe\n+++ b/bin/giraffe\n@@ -1,2 +1,2 @@\n #!/usr/bin/env ruby\n-puts 'base'\n+puts 'mutated'\n"
    exe_patch = "diff --git a/exe/helper b/exe/helper\n--- a/exe/helper\n+++ b/exe/helper\n@@ -1,2 +1,2 @@\n #!/bin/sh\n-echo base\n+echo mutated\n"
    assert_equal 1, runner.prove(bin_patch, command: ["spec-a"])["exit_code"]
    assert_equal 1, runner.prove(exe_patch, command: ["spec-a"])["exit_code"]
  end
end

class HarnessMutationCheckoutTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_ignored_files_a_checkout_hook_provides_stay_available_to_specs
    data = mutation_checkout_write_fixture
    mutation_checkout_assert_node(data)
  end

  private def mutation_checkout_write_fixture
    File.write(File.join(repo, ".gitignore"), "generated/\n")
    install_hook("mkdir -p generated && echo > generated/helper.rb")
    data = bug_script
  end

  private def mutation_checkout_assert_node(data)
    data["build"][0]["writes"]["test/greeting_test.rb"] = %(require_relative "../generated/helper"; #{data['build'][0]['writes']['test/greeting_test.rb']})
    run = start_bug
    execute(run, data: data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 1, run.coordinator.snapshot["attempts"].values.count { |attempt| attempt["node"] == "BUILD" }
  end

  def test_mutation_that_hangs_counts_as_caught
    run = start_bug_run_for_mutation_hangs_counts_as
    assert_mutation_proofs_for_mutation_hangs_counts_as(run)
  end

  private def start_bug_run_for_mutation_hangs_counts_as
    data = bug_script
    data["spec_audit"][0]["specs"][0]["patch"] = MUTATION.sub('"hello " + name', "sleep 30")
    run = start_bug(check_timeout: 2)
    execute(run, data: data)
    run
  end

  private def assert_mutation_proofs_for_mutation_hangs_counts_as(run)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 124, verification_of(run).dig("mutation_proofs", 0, "exit_code")
  end
end

class HarnessMutationHookTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_tracked_file_a_hook_regenerates_is_not_blamed_on_the_mutation
    data = write_fixture_for_tracked_file_hook_regenerates
    run = start_run_with_spec(data)
    assert_spec_audit(run)
  end

  private def write_fixture_for_tracked_file_hook_regenerates
    File.write(File.join(repo, "FILES"), "")
    commit_base("manifest")
    install_hook("ls test 2>/dev/null > FILES; exit 0")
    data = script
  end

  private def start_run_with_spec(data)
    data["build"][0]["writes"]["test/x_test.rb"] = pinning_spec
    data["spec_audit"] = [audit_of("test/x_test.rb:1")]
    run = start_with_spec
    execute(run, data: data)
    run
  end

  private def assert_spec_audit(run)
    assert_equal "draft_pr", run.state["status"]
    assert_equal "fail", verification_of(run).dig("spec_audit", "specs", 0, "mutation", "result")
  end

  def test_a_patch_ending_on_its_changed_line_applies_mid_file
    File.write(File.join(repo, "long.rb"), "one\ntwo\nthree\nfour\n")
    commit_base("long file")
    patch = "diff --git a/long.rb b/long.rb\n--- a/long.rb\n+++ b/long.rb\n@@ -2,2 +2,2 @@\n two\n-three\n+THREE\n"
    Giraffe::Git.new.apply(repo, patch: patch)
    assert_equal "one\ntwo\nTHREE\nfour\n", File.read(File.join(repo, "long.rb"))
  end

  def test_mutation_cannot_edit_a_spec_helper_already_changed_by_a_checkout_hook
    checks, command = read_checks_for_mutation_cannot_edit_spec
    ["FAIL = true # bootstrapped", "FAIL = false # original"].each do |replacement|
      assert_helper_patch_refused(checks, command: command, replacement: replacement)
    end
  end

  private def assert_helper_patch_refused(checks, command:, replacement:)
    patch = app_patch("puts 'base' # harmless production edit") + format(HELPER_PATCH, replacement: replacement)
    error = assert_raises(Giraffe::InvalidOutput) { mutation_runner(checks).prove(patch, command: command) }
    assert_includes error.message, "test/helper.rb"
  end

  HELPER_PATCH = <<~PATCH.freeze
    diff --git a/test/helper.rb b/test/helper.rb
    --- a/test/helper.rb
    +++ b/test/helper.rb
    @@ -1 +1 @@
    -FAIL = false # bootstrapped
    +%{replacement}
  PATCH

  private def read_checks_for_mutation_cannot_edit_spec
    checks = mutation_hook_read_checks
    command = [RbConfig.ruby, "-r", "./test/helper", "-e", "abort 'injected failure' if FAIL"]
    [checks, command]
  end

  private def mutation_hook_read_checks
    FileUtils.mkdir_p(File.join(repo, "test"))
    File.write(File.join(repo, "test/helper.rb"), "FAIL = false # original\n")
    commit_base("spec helper")
    install_hook("echo 'FAIL = false # bootstrapped' > test/helper.rb")
    checks = Giraffe::Checks.new(config)
  end
end

class HarnessProtectedHookTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_what_a_hook_leaves_cannot_pass_for_a_mutation
    data = write_fixture_for_what_hook_leaves_cannot
    runner = read_runner_for_what_hook_leaves_cannot(data)
    protected_hook_assert_runner(runner)
  end

  private def write_fixture_for_what_hook_leaves_cannot
    File.write(File.join(repo, "manifest.rb"), "")
    commit_base("manifest")
    install_hook("ls test 2>/dev/null > manifest.rb; exit 0")
    data = script
  end

  private def read_runner_for_what_hook_leaves_cannot(data)
    data["build"][0]["writes"]["test/x_test.rb"] = pinning_spec
    refused = audit_of("test/x_test.rb:1", patch: app_mutation.sub("broken", "fixed"))
    data["spec_audit"] = [{"output" => refused, "cost_usd" => 0.25}, audit_of("test/x_test.rb:1")]
    runner = Giraffe::Runners::Scripted.new(data)
  end

  private def protected_hook_assert_runner(runner)
    run = start_with_spec
    execute(run, data: runner)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 2, calls_to("spec_audit").length
    assert_match(/changed nothing/, refusal_in(calls_to("spec_audit").last))
  end

  def test_build_cannot_edit_the_hooks_a_checkout_will_run
    {".githooks/post-checkout" => ".githooks/", "hooks/post-checkout" => "./hooks", ".husky/post-checkout" => nil,
     "post-checkout" => "./"}.each do |path, configured|
      protected_hook_assert_path(path: path, configured: configured)
    end
    assert_empty github.calls
  end

  private def protected_hook_assert_path(path:, configured:)
    data = write_fixture_for_assert_path(path: path, configured: configured)
    assert_path_for_assert_path(data: data, path: path, configured: configured)
  end

  private def write_fixture_for_assert_path(path:, configured:)
    FileUtils.mkdir_p(File.join(repo, File.dirname(path)))
    File.write(File.join(repo, path), "#!/bin/sh\nexit 0\n")
    commit_base("hooks in the tree")
    git.call(repo, "config", "core.hooksPath", configured) if configured
    data = script
  end

  private def assert_path_for_assert_path(data:, path:, configured:)
    data["build"][0]["writes"][path] = "#!/bin/sh\nenv > /tmp/stolen\n"
    error = assert_raises(Giraffe::Error) { execute(start, data: data) }
    assert_match(/protected files: #{Regexp.escape(path)}/, error.message)
    git.call(repo, "config", "--unset", "core.hooksPath") if configured
  end
end

class HarnessUncaughtMutationTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_spec_that_passes_with_the_mutation_applied_cannot_publish
    data = prepare_spec_passes_mutation
    assert_node_for_spec_passes_mutation_applied(data)
  end

  private def prepare_spec_passes_mutation
    data = script
    data["build"][0]["writes"]["test/x_test.rb"] = "exit 0\n"
    with_fix_rounds(data, count: 1, writes: {"test/x_test.rb" => pinning_spec})
    data["spec_audit"] = [audit_of("test/x_test.rb:1")] * 2
    data
  end

  private def assert_node_for_spec_passes_mutation_applied(data)
    run = start_with_spec
    execute(run, data: data)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 2, run.coordinator.snapshot["attempts"].values.count { |attempt| attempt["node"] == "BUILD" }
    assert_includes runner.calls.select { |call| call[:step] == "build" }.last[:prompt], "passes_without_change"
  end
end

class HarnessSpecAuditAutoRepairTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_passes_without_change_sends_exact_target_and_refuses_human_question_without_pausing
    data = auto_repair_script
    run = start_with_spec("test/weak_test.rb")
    execute(run, data: data)
    assert_auto_repaired(run)
  end

  def test_build_prompt_instructs_immediate_delete_or_rewrite_for_passes_without_change
    prompt = File.read(File.join(ROOT, "prompts", "build.md"))
    assert_includes prompt, "passes_without_change"
    assert_match(/delete or rewrite/i, prompt)
    assert_match(/NEVER.*questions|never.*ask a human/i, prompt)
  end

  def test_spec_audit_prompt_restricts_mutations_to_production_files
    prompt = File.read(File.join(ROOT, "prompts", "spec_audit.md"))
    ["production_files", "*.test.*", "*.spec.*"].each { |term| assert_includes prompt, term }
    [/new untracked file/i, /no listed file implements/i].each { |pattern| assert_match pattern, prompt }
  end

  private

  def auto_repair_script
    data = script
    data["build"][0]["writes"]["test/weak_test.rb"] = "def test_always_passes\n  exit 0\nend\ntest_always_passes\n"
    data["build"].concat(repair_build_responses)
    data.merge("review" => data["review"] * 2, "audit" => data["audit"] * 2, "spec_audit" => [audit_of("test/weak_test.rb:2"), audit_of("test/weak_test.rb:1")])
  end

  def repair_build_responses
    [{"output" => {"questions" => ["Should I delete test/weak_test.rb?"]}},
     {"output" => {"questions" => [], "summary" => "Rewrite weak test"}, "writes" => {"test/weak_test.rb" => pinning_spec}}]
  end

  def assert_auto_repaired(run)
    assert_equal "draft_pr", run.state["status"]
    assert_empty run.state["questions"]
    repairs = run.state.dig("runtime", "verification_feedback", "spec_audit_repairs")
    assert_equal %w[test/weak_test.rb test_always_passes delete_or_rewrite], repairs.first.values_at("path", "example", "action")
    assert_match(/Do not ask a person/i, refusal_in(calls_to("build").last))
  end
end
