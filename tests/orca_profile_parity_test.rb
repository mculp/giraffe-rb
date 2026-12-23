# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/orca_profile_fixture"

class OrcaProfileParityTest < Minitest::Test
  include OrcaProfileFixture

  def test_relative_paths_resolve_from_config_dir_even_outside_repo_and_sandbox_checks_coexists_with_build_sandbox
    other = File.join(tmp, "elsewhere").tap { |dir| FileUtils.mkdir_p(dir) }
    loaded = Dir.chdir(other) { Giraffe::Config.load(config_path) }
    assert_equal [repo, File.join(repo, ".giraffe", "orca-runs"), true, "standard"],
                 [loaded["repo"], loaded["runs_dir"], loaded["sandbox_checks"], loaded["build_sandbox"]]
    assert_equal File.join(repo, "README.md"), loaded["profiles"]["instructions"].first["path"]
  end

  def test_client_parity_keys_are_accepted_while_unknown_typos_stay_rejected
    loaded = Giraffe::Config.load(write_orca_config(client_parity_extras))
    assert_equal({"RAILS_ENV" => "test"}, loaded["check_env"])
    assert_equal [["bin/test"]], loaded["build_commands"]
    assert_raises(Giraffe::Error) { Giraffe::Config.load(write_orca_config("modle" => "sonnet")) }
  end

  def test_instructions_and_role_skills_reach_all_eight_role_prompts
    cfg = Giraffe::Config.load(write_orca_config("sandbox_checks" => false, "workflow" => {"finish" => "PUBLISH", "settings" => {"INVESTIGATE" => {"enabled" => true}}}))
    runner = Giraffe::Runners::Scripted.new(scripted_responses)
    Giraffe::Harness.new(Giraffe::Run.start(cfg.pinned, ticket: ticket), runner: runner, github: FakeGitHub.new).run
    ROLES.each { |role| assert_role_profiles(runner: runner, role: role) }
  end

  def test_workflow_finish_verify_caps_run_at_verify_with_zero_push_or_pr
    cfg, github = Giraffe::Config.load(write_orca_config("sandbox_checks" => false)), FakeGitHub.new
    state = Giraffe::Harness.new(Giraffe::Run.start(cfg.pinned, ticket: ticket), runner: Giraffe::Runners::Scripted.new(scripted_responses), github: github).run
    assert_equal ["verified", []], [state["status"], github.calls]
    assert_equal ["main"], run_git(origin, "for-each-ref", "--format=%(refname:short)", "refs/heads").lines.map(&:strip)
  end

  def test_control_observe_exits_zero_with_valid_json
    out, err, status = Open3.capture3(RbConfig.ruby, BIN, "control", "--config", config_path, stdin_data: '{"action":"observe"}')
    assert status.success?, "control observe failed: #{err}"
    parsed = JSON.parse(out)
    assert_equal "example/app", parsed.dig("project", "github_repo")
  end

  def test_adopt_pr_via_control_stops_at_plan_with_zero_code_changes_or_push
    base_sha, pr_head = run_git(repo, "rev-parse", "main"), add_pr_branch_commit
    cfg_file = write_orca_config("sandbox_checks" => false, "gh_bin" => write_gh_stub(pr_data: sample_pr_payload(base_sha: base_sha, head_sha: pr_head)))
    review = control_json(cfg_file, payload: {"action" => "review", "pull_request" => {"number" => 9}, "workflow_id" => Giraffe::Workflows::Contract::ADOPT_PR_ID})
    assert_adopt_pr_stops_at_plan(cfg_file: cfg_file, review: review, base_sha: base_sha, pr_head: pr_head)
  end

  private

  def client_parity_extras
    {"lint" => [["bin/test"]], "screen_checks" => [["bin/test"]], "check_env" => {"RAILS_ENV" => "test"},
     "build_commands" => [["bin/test"]], "validate_commands" => [["bin/test"]], "verify_checks" => [["bin/test"]],
     "spec_batch_command" => [RbConfig.ruby, "{specs}"], "spec_concurrency" => 2, "spec_paths" => ["test/"],
     "dry_run" => false, "poll_seconds" => 5, "wait_timeout" => 60, "notify_command" => nil, "gh_bin" => "gh",
     "input_cap_bytes" => 65_536, "ticket_image_count" => 3, "ticket_image_bytes" => 512_000, "prior_art" => true}
  end

  def assert_role_profiles(runner:, role:)
    texts = prompt_payload(runner, role: role).fetch("preferences_and_skills").map { |entry| entry["text"] }
    assert texts.any? { |text| text.include?("INSTRUCTION_README_MARKER") }, "#{role} missing README instructions"
    assert texts.any? { |text| text.include?("SKILL_#{role.upcase}_MARKER") }, "#{role} missing role skill"
  end

  def add_pr_branch_commit
    run_git(repo, "checkout", "-q", "-b", "feat/pr-9")
    File.write(File.join(repo, "app.rb"), "def greeting = 'pr-change'\n")
    run_git(repo, "add", "app.rb")
    run_git(repo, "-c", "user.name=Test", "-c", "user.email=test@example.test", "-c", "commit.gpgsign=false", "commit", "-q", "-m", "pr commit")
    run_git(repo, "rev-parse", "HEAD").tap { run_git(repo, "checkout", "-q", "main") }
  end

  def control_json(cfg_file, payload:)
    out, err, status = Open3.capture3(RbConfig.ruby, BIN, "control", "--config", cfg_file, stdin_data: JSON.generate(payload))
    assert status.success?, "control failed: #{err}"
    JSON.parse(out)
  end

  def assert_adopt_pr_stops_at_plan(cfg_file:, review:, base_sha:, pr_head:)
    assert_equal ["PLAN", pr_head], [review.dig("workflow", "finish"), review["base_sha"]]
    cfg = Giraffe::Config.load(cfg_file, overrides: {"base" => pr_head})
    run = start_adopt_pr_run(cfg, base_sha: base_sha, pr_head: pr_head)
    assert_adopt_pr_clean_stop(run, pr_head: pr_head)
  end

  def start_adopt_pr_run(cfg, base_sha:, pr_head:)
    plan = Giraffe::Workflows::Library.new(cfg).resolve(Giraffe::Workflows::Contract::ADOPT_PR_ID)
    pr_ticket = ticket.merge("id" => "PR-9", "pull_request" => {"number" => 9, "base_sha" => base_sha, "head_sha" => pr_head})
    Giraffe::Run.start(cfg.pinned(plan), ticket: pr_ticket)
  end

  def assert_adopt_pr_clean_stop(run, pr_head:)
    github = FakeGitHub.new
    state = Giraffe::Harness.new(run, runner: Giraffe::Runners::Scripted.new(scripted_responses), github: github).run
    assert_equal "planned", state["status"]
    assert_equal pr_head, run_git(File.join(run.directory, "worktree"), "rev-parse", "HEAD")
    assert_empty github.calls
  end
end

class BuildRepoChecksTest < Minitest::Test
  include OrcaProfileFixture

  def test_build_receives_repo_checks_and_recovers_from_check_failure_using_check_env
    cfg = Giraffe::Config.load(write_orca_config(build_check_overrides))
    runner = Giraffe::Runners::Scripted.new(failing_then_passing_script)
    state = Giraffe::Harness.new(Giraffe::Run.start(cfg.pinned, ticket: ticket), runner: runner, github: FakeGitHub.new).run
    assert_equal "verified", state["status"]
    assert_build_received_checks_and_failure(runner)
  end

  def test_build_receives_repo_checks_on_ci_watch_and_verify_feedback_batches
    cfg = Giraffe::Config.load(write_orca_config(build_check_overrides))
    payload = Giraffe::Steps::Build::RepoChecks.payload(cfg)
    assert_equal %w[checks spec_command lint build_commands].sort, payload.keys.sort
    assert_includes File.read(File.expand_path("../prompts/build.md", __dir__)), "repo_checks"
  end

  private

  def build_check_overrides
    check = [RbConfig.ruby, "-e", "abort 'missing env' unless ENV['CUSTOM_FLAG'] == 'yes'; require_relative 'app'; abort 'bad' unless greeting == 'fixed'"]
    {"sandbox_checks" => false, "checks" => [check], "build_commands" => [[RbConfig.ruby, "-e", "exit 0"]],
     "lint" => [[RbConfig.ruby, "-e", "exit 0"]], "check_env" => {"CUSTOM_FLAG" => "yes"}}
  end

  def failing_then_passing_script
    first_bad = {"output" => {"questions" => [], "summary" => "First draft"}, "writes" => {"app.rb" => "def greeting = 'still-old'\n"}}
    scripted_responses.merge("build" => [first_bad, build_reply],
                             "review" => Array.new(2) { {"questions" => [], "summary" => "Reviewed", "findings" => []} })
  end

  def assert_build_received_checks_and_failure(runner)
    build_inputs = runner.calls.select { |c| c[:step] == "build" }.map { |c| JSON.parse(c[:prompt].lines.last).fetch("inputs") }
    assert_equal %w[checks spec_command lint build_commands].sort, build_inputs.first.fetch("repo_checks").keys.sort
    assert_equal 2, build_inputs.size
    refute_empty build_inputs.last.fetch("failed_checks")
  end
end
