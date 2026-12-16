# frozen_string_literal: true

module HarnessProofFixture
  include HarnessConstants
  include HarnessDoubles

  # A reported defect in app.rb, with a script that reproduces it, fixes it and audits its regression spec.
  private def bug_script
    data = prepare_bug_script_for_bug_script_2
    prepare_bug_script_with_reproduce(data)
  end

  private def prepare_bug_script_for_bug_script_2
    data = proof_write_fixture
    prepare_bug_script(data)
    data
  end

  private def prepare_bug_script_with_reproduce(data)
    data["reproduce"] = [{"questions" => [], "source" => 'load File.join(Dir.pwd, "app.rb"); abort "wrong greeting" unless greeting("Ada") == "Hello Ada"',
      "steps" => ["Greet Ada"], "expected" => "Hello Ada", "observed" => "hello Ada", "code_path" => ["app.rb:1"],
      "clause_ids" => [clauses[0]], "expected_exit" => 1, "expected_output" => "wrong greeting", "regression_spec" => "test/greeting_test.rb"}]
    prepare_bug_script_for_bug_script(data)
    data
  end

  private def proof_write_fixture
    File.write(File.join(repo, "app.rb"), 'def greeting(name); "hello " + name; end' + "\n")
    git.commit(repo, message: "starting defect")
    git.call(repo, "push", "origin", "main")
    data = script
  end

  private def prepare_bug_script(data)
    data["triage"][0]["bug"] = true
    data["plan"][0]["implementation_plan"]["steps"][0]["evidence"] << {
      "role" => "observed_behavior", "kind" => "reproduction", "ref" => "repro_report", "claim" => "Greeting has wrong case"}
  end

  private def prepare_bug_script_for_bug_script(data)
    data["build"][0]["writes"] = {
      "app.rb" => 'def greeting(name); "Hello " + name; end' + "\n",
      "test/greeting_test.rb" => 'require_relative "../app"; abort "wrong greeting" unless greeting("Ada") == "Hello Ada"' + "\n"}
    data["spec_audit"] = [{"questions" => [], "specs" => [{"ref" => "test/greeting_test.rb:1", "behavior" => "Requested greeting keeps the name",
      "classes" => [], "patch" => MUTATION}]}]
  end

  private def start_bug(**overrides) = start(**{checks: [[RbConfig.ruby, "test/greeting_test.rb"]], spec_command: [RbConfig.ruby, "{spec}"]}, **overrides)

  private def new_file_patch(path) = "diff --git a/#{path} b/#{path}\nnew file mode 100644\n--- /dev/null\n+++ b/#{path}\n@@ -0,0 +1 @@\n+abort 'boom'\n"

  private def verification_of(run)
    record = run.coordinator.snapshot["artifacts"].find { |row| row["family"] == "verification" && row["status"] == "current" }
    JSON.parse(File.read(File.join(run.directory, record["content_ref"])))
  end

  private def assert_recorded_spec_audit(proof, run:, specs:)
    section = assert_specs(proof: proof, run: run, specs: specs)
    proof_assert_mutation(specs: specs, section: section)
  end

  private def assert_specs(proof:, run:, specs:)
    section = proof.fetch("spec_audit")
    assert_equal %w[candidate_sha base_sha specs], section.keys
    assert_equal [proof["candidate_sha"], run.state.dig("runtime", "base_sha")], section.values_at("candidate_sha", "base_sha")
    assert_equal specs, section["specs"]
    section
  end

  private def proof_assert_mutation(specs:, section:)
    assert_equal [%w[ref behavior classes mutation]] * specs.length, section["specs"].map(&:keys)
    assert_equal [%w[change result]] * specs.length, section["specs"].map { |spec| spec["mutation"].keys }
  end

  private def spec_proposal(ref, patch: MUTATION) = {"ref" => ref, "behavior" => "does it", "classes" => [], "patch" => patch}

  private def proposal_error(specs, paths: %w[spec/a_spec.rb spec/b_spec.rb])
    assert_raises(PrGraph::SpecAuditContract::SpecAuditError) do
      PrGraph::SpecAuditContract.new.validate_proposal!(specs, candidate_sha: SHA_A, base_sha: SHA_B, spec_paths: paths)
    end
  end

  private def mutation_runner(checks, **options)
    target = Giraffe::MutationRunner::Target.new(worktree: repo, candidate: git.head(repo))
    Giraffe::MutationRunner.new(git: git, checks: checks, target: target, **options)
  end

  private def app_patch(line) = "diff --git a/app.rb b/app.rb\n--- a/app.rb\n+++ b/app.rb\n@@ -1 +1 @@\n-puts 'base'\n+#{line}\n"

  private def app_mutation = "diff --git a/app.rb b/app.rb\n--- a/app.rb\n+++ b/app.rb\n@@ -1 +1 @@\n-puts 'fixed'\n+puts 'broken'\n"

  private def pinning_spec = %(abort "wrong" unless File.read("app.rb").include?("fixed")\n)

  private def audit_of(ref, patch: app_mutation) = {"questions" => [], "specs" => [{"ref" => ref, "behavior" => "Greets", "classes" => [], "patch" => patch}]}

  private def start_with_spec(path = "test/x_test.rb", **overrides) = start(**{checks: [[RbConfig.ruby, path]], spec_command: [RbConfig.ruby, "{spec}"]}, **overrides)
end
