# frozen_string_literal: true

require "minitest/autorun"
require "shellwords"
require "shellwords"
require "tmpdir"
require "timeout"
require "open3"
require_relative "../lib/giraffe/control"

class ControlTest < Minitest::Test
  CLI = File.expand_path("../bin/giraffe", __dir__)

  def setup
    @dir = Dir.mktmpdir("giraffe control ")
    @root = File.join(@dir, "runs")
    @repo = File.join(@dir, "app")
    @path = File.join(@dir, "config.json")
    @script = File.join(@dir, "script.json")
    Dir.mkdir(@repo)
    git("init", "-b", "main")
    git("remote", "add", "origin", File.join(@dir, "offline.git"))
    advance_base
    @config = {"repo" => @repo, "github_repo" => "example/app", "base" => "main", "runner" => "scripted",
               "script" => @script, "store" => "local", "runs_dir" => @root, "spec_command" => ["ruby", "{spec}"],
               "checks" => [["true"]]}
    File.write(@path, JSON.generate(@config))
    @ticket = {"id" => "DEMO-1", "title" => "A greeting", "description" => "Private details"}
    File.write(@script, JSON.generate(triage: [{questions: ["Who?", "Where?"]}, {questions: ["Which date?"]}]))
  end

  def teardown = FileUtils.remove_entry(@dir)

  def git(*args)
    out, process = Open3.capture2e("git", *args, chdir: @repo)
    raise out unless process.success?
    out.strip
  end

  def advance_base(dir = @repo)
    git("-C", dir, "-c", "user.name=Test", "-c", "user.email=test@example.org", "-c", "core.hooksPath=/dev/null",
        "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "base")
  end

  def control(env: {}, **fields)
    out, err, process = Open3.capture3(env, RbConfig.ruby, CLI, "control", "--config", @path, stdin_data: JSON.generate(fields), chdir: @dir)
    return JSON.parse(out) if process.success?
    error = JSON.parse(err)
    raise Giraffe::Error, error["code"] || error.fetch("error")
  end

  def rejected(pattern, env: {}, **fields)
    assert_match pattern, assert_raises(Giraffe::Error) { control(env: env, **fields) }.message
  end

  def review = control(action: "review", ticket: @ticket)
  def launch(plan = review) = {action: "start", ticket: @ticket, fingerprint: plan["fingerprint"], request_id: plan["request_id"]}
  def change(run, action) = {action: action, id: run.fetch("run_id"), revision: run.fetch("revision"), request_id: SecureRandom.uuid}

  def settled(id)
    Timeout.timeout(15) do
      loop do
        row = control(action: "observe", id: id)["run"]
        return row if row["actions"].include?("answer") || row["status"] == "paused"
        sleep 0.04
      end
    end
  end

  def test_artifact_lookup_cannot_override_the_configured_directory
    request = {action: "artifact", id: SecureRandom.uuid, artifact_id: SecureRandom.uuid}
    rejected(/invalid/, **request.merge(path: @dir))
    rejected(/invalid/, **request.except(:id))
    rejected(/artifact_unavailable/, **request)
    rejected(/artifact_unavailable/, **request.merge(artifact_id: "../outside"))
    refute File.exist?(@root)
  end

  def test_review_is_private_and_bound_to_the_ticket_config_and_commit
    plan = review
    assert_equal @ticket.slice("id", "title"), plan["ticket"]
    assert_equal 25, plan.dig("project", "run_budget_usd")
    assert_equal git("rev-parse", "HEAD"), plan["base_sha"]
    refute_match(/Private details|#{Regexp.escape(@dir)}|script.json|spec_command/, JSON.generate(plan))
    request = launch(plan)
    rejected(/changed/, **request.merge(request_id: SecureRandom.uuid))
    rejected(/changed/, **request.merge(ticket: @ticket.merge("description" => "Changed")))
    File.write(@path, JSON.generate(@config.merge("run_budget_usd" => 99)))
    rejected(/changed/, **request)
    File.write(@path, JSON.generate(@config))
    advance_base
    rejected(/changed/, **request)
    refute File.exist?(@root)
  end

  def test_review_shows_effective_backend_and_destination_without_paths
    local_project = review["project"]
    assert_equal "local", local_project["store"]
    assert_equal "local", local_project["backend"]
    assert_equal "This machine", local_project["destination"]
    refute_match(/temper/i, JSON.generate(local_project))

    File.write(@path, JSON.generate(@config.merge("store" => "mirrored", "context" => "+team/runs")))
    temper_project = review["project"]
    assert_equal "mirrored", temper_project["store"]
    assert_equal "temper", temper_project["backend"]
    assert_equal "+team/runs", temper_project["destination"]

    File.write(@path, JSON.generate(@config.merge("store" => "mirrored", "backend" => "sqlite",
                                                  "database" => File.join(@dir, "private", "team.sqlite3"))))
    sqlite_project = review["project"]
    assert_equal "sqlite", sqlite_project["backend"]
    assert_equal "team.sqlite3", sqlite_project["destination"]
    refute_includes JSON.generate(sqlite_project), @dir
  end

  def test_review_refuses_mismatched_origin_and_dirty_checkout
    File.write(@path, JSON.generate(@config.merge("runner" => "claude")))
    rejected(/origin/, action: "review", ticket: @ticket)
    git("remote", "set-url", "origin", "git@github.com:example/app.git")
    File.write(File.join(@repo, "changes"), "local")
    rejected(/dirty/, action: "review", ticket: @ticket)
    File.delete(File.join(@repo, "changes"))
    assert_equal "claude", review.dig("project", "runner")
    refute File.exist?(@root)
  end

  def test_review_checks_the_exact_github_ssh_over_443_destination
    File.write(@path, JSON.generate(@config.merge("runner" => "claude")))
    git("remote", "set-url", "origin", "ssh://git@ssh.github.com:443/example/app.git")
    assert_equal "claude", review.dig("project", "runner")
    %w[ssh.github.com:443/other/app.git ssh.github.com:44/example/app.git ssh.github.com.invalid:443/example/app.git].each do |target|
      git("remote", "set-url", "origin", "ssh://git@#{target}")
      rejected(/origin/, action: "review", ticket: @ticket)
    end
  end

  def test_no_run_without_review_or_with_dry_run_or_sensitive_data
    rejected(/invalid/, **launch.merge(request_id: nil))
    rejected(/changed/, **launch.merge(fingerprint: nil))
    rejected(/ticket/, action: "review", ticket: @ticket.except("title"))
    rejected(/ticket/, action: "review", ticket: @ticket.merge("url" => ["path"]))
    rejected(/ticket/, action: "review", ticket: @ticket.merge("description" => "x" * 131_073))
    rejected(/sensitive/, action: "review", ticket: @ticket.merge("description" => "lin_api_" + "a" * 35))
    File.write(@path, JSON.generate(@config.merge("dry_run" => true)))
    rejected(/dry_run/, **launch)
    refute File.exist?(@root)
  end

  def test_start_then_answer_resume_and_cancel_the_exact_run
    plan = review
    request = launch(plan)
    handles = 2.times.map { Thread.new { control(**request) } }.map(&:value)
    assert_equal handles[0], handles[1]
    assert_equal %w[request_id run_id status], handles.first.keys.sort
    id = handles.first["run_id"]
    run = settled(id)
    assert_equal 1, control(action: "observe")["runs"].length
    assert_equal plan["base_sha"], Giraffe::Run.load(File.join(@root, id, "run.jsonl")).config["base"]
    assert_equal %w[answer cancel], run["actions"].sort
    rejected(/unavailable/, **change(run, "resume"))
    rejected(/unavailable/, **change(run, "sync"))
    rejected(/invalid/, **change(run, "publish"))
    rejected(/invalid/, **change(run, "answer").merge(answer: "  ", question_id: "missing"))
    stale = change(run, "cancel")
    first, second = run["questions"]
    reply = change(run, "answer").merge(question_id: first.fetch("id"), answer: "--help\nPrivate reply")
    assert_equal control(**reply), control(**reply)
    rejected(/different command/, **reply.merge(answer: "Changed"))
    rejected(/stale revision/, **stale)
    partial = control(action: "observe", id: id)["run"]
    assert_equal [second], partial["questions"]
    assert_equal run["cursor"], partial["cursor"]
    refute_includes JSON.generate(partial), "Private reply"
    control(**change(partial, "answer"), question_id: second["id"], answer: "On the home page")
    ready = control(action: "observe", id: id)["run"]
    assert_equal %w[cancel resume], ready["actions"].sort
    resume = change(ready, "resume")
    accepted = control(**resume)
    later = settled(id)
    assert_equal "Which date?", later.dig("questions", 0, "text")
    assert_equal accepted, control(**resume)
    cancel = change(later, "cancel")
    assert_equal control(**cancel), control(**cancel)
    final = control(action: "observe", id: id)["run"]
    assert_empty final["actions"]
    assert_equal "cancelled", final["status"]
    rejected(/unavailable/, **change(final, "resume"))
  end

  def test_only_runs_matching_the_trusted_config_can_be_controlled
    run = settled(control(**launch)["run_id"])
    rejected(/invalid/, **change(run, "cancel").merge(id: "../other"))
    rejected(/invalid/, **change(run, "cancel").except(:revision))
    File.write(@path, JSON.generate(@config.merge("github_repo" => "another/app")))
    observed = control(action: "observe", id: run["run_id"])["run"]
    assert_empty observed["actions"]
    rejected(/project/, **change(run, "cancel"))
    refute File.exist?(File.join(@root, run["run_id"], "cancel.request"))
  end

  def test_controls_survive_additions_to_the_catalog_but_never_a_replacement_or_removal
    catalog = {"workflow_checks" => {"Pinned" => ["true"]}, "workflow_models" => ["sonnet"]}
    File.write(@path, JSON.generate(@config.merge(catalog)))
    row = settled(control(**launch)["run_id"])
    changed = {"workflow_checks" => {"Pinned" => ["true"], "New" => ["false"]}, "workflow_models" => %w[haiku sonnet]}
    actions = lambda do |options|
      File.write(@path, JSON.generate(@config.merge(options)))
      control(action: "observe", id: row["run_id"])["run"]["actions"]
    end
    assert_includes actions.call(changed), "answer"
    assert_empty actions.call(changed.merge("workflow_checks" => {"Pinned" => ["false"]}))
    assert_empty actions.call(changed.merge("workflow_models" => ["haiku"]))
    assert_empty actions.call(changed.merge("checks" => [["false"]]))
    assert_includes actions.call(changed), "cancel"
    tool = {"version" => "1", "argv" => ["sel"], "inputs" => [], "outputs" => ["tests"],
            "capabilities" => {"network" => false, "writes" => false},
            "limits" => {"timeout_seconds" => 5, "max_output_bytes" => 100}}
    pinned_config = @config.merge("workflow_tools" => {"Sel" => tool})
    File.write(@path, JSON.generate(pinned_config))
    row = settled(control(**launch)["run_id"])
    with_tools = ->(tools) { actions.call("workflow_tools" => tools) }
    assert_includes with_tools.call("Sel" => tool, "Other" => tool), "cancel"
    assert_empty with_tools.call("Sel" => tool.merge("version" => "2"))
    assert_empty with_tools.call("Sel" => tool.merge("argv" => ["other"]))
    assert_empty with_tools.call({})
    File.write(@path, JSON.generate(pinned_config))
    assert_equal "accepted", control(**change(row, "cancel"))["status"]
  end

  def test_an_active_writer_only_accepts_a_cancellation_request
    row = settled(control(**launch)["run_id"])
    id = row.fetch("run_id")
    run = Giraffe::Run.load(File.join(@root, id, "run.jsonl"))
    run.lock do
      assert_equal ["cancel"], control(action: "observe", id: id)["run"]["actions"]
      rejected(/unavailable/, **change(row, "answer"), question_id: row["questions"][0]["id"], answer: "No")
      assert_equal "accepted", control(**change(row, "cancel"))["status"]
      assert run.cancel_requested?
      assert_empty control(action: "observe", id: id)["run"]["actions"]
    end
  end

  def test_run_commands_never_write_through_links_or_wait_on_a_pipe
    row = settled(control(**launch)["run_id"])
    dir = File.join(@root, row["run_id"])
    outside = File.join(@dir, "outside")
    Dir.mkdir(outside)
    File.symlink(outside, File.join(dir, ".requests"))
    rejected(/unsafe request directory/, **change(row, "cancel"))
    assert_empty Dir.children(outside)
    File.unlink(File.join(dir, ".requests"))
    target = File.join(outside, "file")
    link = File.join(dir, "cancel.request")
    File.symlink(target, link)
    rejected(/unsafe run file/, **change(row, "cancel"))
    refute File.exist?(target)
    File.unlink(link)
    lock = File.join(dir, "harness.lock")
    File.unlink(lock)
    File.mkfifo(lock, 0o600)
    rejected(/unsafe run file/, action: "observe", id: row["run_id"])
  end

  def test_mirrored_runs_can_sync_but_an_unsubstantiated_draft_cannot_be_propagated
    File.write(@path, JSON.generate(@config.merge("store" => "mirrored", "backend" => "sqlite")))
    id = control(**launch)["run_id"]
    row = settled(id)
    assert_includes row["actions"], "sync"
    assert_equal "accepted", control(**change(row, "sync"))["status"]
    run = Giraffe::Run.load(File.join(@root, id, "run.jsonl"))
    run.update(status: "draft_pr", questions: [])
    draft = control(action: "observe", id: id)["run"]
    assert_equal "unconfirmed", draft["status"]
    assert_empty draft["actions"]
    rejected(/unavailable/, **change(draft, "sync"))
    rejected(/unavailable/, **change(draft, "cancel"))
  end

  def test_restored_read_only_run_advertises_no_mutating_actions_and_refuses_commands
    File.write(@path, JSON.generate(@config.merge("store" => "mirrored", "backend" => "sqlite")))
    id = control(**launch)["run_id"]
    row = settled(id)
    assert_includes row["actions"], "sync"
    assert_includes row["actions"], "cancel"

    run_path = File.join(@root, id, "run.jsonl")
    File.write(Giraffe::LocalStore.sibling(run_path, ".inspected.json"), JSON.generate("read_only" => true))
    observed = control(action: "observe", id: id)["run"]
    assert_equal true, observed.dig("inspection", "read_only")
    assert_empty observed["actions"]
    %w[sync cancel resume].each do |action|
      rejected(/unavailable/, **change(observed, action))
    end
  end

  def test_adopt_pr_review_and_start_fetches_missing_head_and_pins_context
    base = git("rev-parse", "HEAD")
    remote = File.join(@dir, "remote")
    git("clone", "--quiet", @repo, remote)
    git("-C", remote, "checkout", "-q", "-b", "feat/adopt")
    advance_base(remote)
    head = git("-C", remote, "rev-parse", "HEAD")
    git("remote", "set-url", "origin", "git@github.com:example/app.git")
    env = setup_gh(remote)
    write_pr(base, head)
    write_threads("Private review thread")

    plan = control(env: env, action: "review", pull_request: {number: 42, repository: "example/app"}, workflow_id: "adopt-pr")
    expected_pr = {"number" => 42, "repository" => "example/app", "base_sha" => base,
                   "head_sha" => head, "base_ref" => "main", "head_ref" => "feat/adopt"}
    assert_equal({"id" => "PR-42", "title" => "Fix adopt PR flow"}, plan["ticket"])
    assert_equal head, plan["base_sha"]
    assert_equal "adopt-pr", plan.dig("workflow", "id")
    assert_equal "example/app", plan.dig("project", "github_repo")
    assert_equal expected_pr, plan["pull_request"]
    refute_match(/Private PR body|Private comment|Private review|diff --git/, JSON.generate(plan))
    refute File.exist?(@root)
    refute File.exist?(@ssh_log)
    assert_raises(RuntimeError) { git("rev-parse", "--verify", "--quiet", "#{head}^{commit}") }

    start_req = {action: "start", pull_request: {number: 42, repository: "example/app"}, workflow_id: "adopt-pr",
                 fingerprint: plan["fingerprint"], request_id: plan["request_id"]}
    stale_sha = "1" * 40
    with_env(env) do
      [{headRefOid: stale_sha}, {baseRefOid: stale_sha}, {body: "Edited"}].each do |change|
        write_pr(base, head, **change)
        direct_rejected(/changed/, **start_req)
      end
      write_pr(base, head)
      write_threads("Updated thread")
      direct_rejected(/changed/, **start_req)
      write_threads("Private review thread")
      git("remote", "set-url", "origin", "git@github.com:other/app.git")
      direct_rejected(/origin/, **start_req)
    end
    refute File.exist?(@ssh_log)
    refute File.exist?(@root)

    git("remote", "set-url", "origin", "git@github.com:example/app.git")
    before = [git("rev-parse", "HEAD"), git("symbolic-ref", "--short", "HEAD"), git("for-each-ref")]
    handle = control(env: env, **start_req)
    assert_equal "accepted", handle["status"]
    assert File.exist?(@ssh_log)
    assert_equal head, git("rev-parse", "--verify", "#{head}^{commit}")
    assert_equal before, [git("rev-parse", "HEAD"), git("symbolic-ref", "--short", "HEAD"), git("for-each-ref")]
    assert_empty git("status", "--porcelain")

    row = settled(handle["run_id"])
    run = Giraffe::Run.load(File.join(@root, handle["run_id"], "run.jsonl"))
    assert_equal head, run.config["base"]
    assert_equal "PR-42", run.state.dig("ticket", "id")
    assert_equal expected_pr, run.state.dig("ticket", "pull_request")
    description = run.state.dig("ticket", "description")
    ["Private PR body", "Private comment", "Private review note", "Private review thread"].each { |text| assert_includes description, text }
    assert_equal "accepted", control(**change(row, "cancel"))["status"]
  end

  def test_adopt_pr_rejects_mismatched_workflow_injected_input_and_invalid_prs
    base, head = git("rev-parse", "HEAD"), "2" * 40
    env = setup_gh
    request = {action: "review", pull_request: {number: 42}, workflow_id: "adopt-pr"}
    with_env(env) do
      direct_rejected(/Adopt PR/, Giraffe::Workflows::Invalid, action: "review", pull_request: {number: 42})
      direct_rejected(/Adopt PR/, Giraffe::Workflows::Invalid, action: "review", ticket: @ticket, workflow_id: "adopt-pr")
      direct_rejected(/invalid/, **request.merge(ticket: @ticket))
      direct_rejected(/invalid/, **request.merge(issue: "#42"))
      direct_rejected(/pull_request/, **request.merge(pull_request: {number: 42, base_sha: base}))
      direct_rejected(/pull_request/, **request.merge(pull_request: {number: 0}))
      direct_rejected(/pull_request/, **request.merge(pull_request: {number: 42, repository: "other/app"}))
      refute File.exist?(File.join(@gh_state, "gh.log"))

      write_threads
      [{url: "https://github.com/other/app/pull/42"}, {number: 99}, {state: "CLOSED"}, {isCrossRepository: true},
       {headRepositoryOwner: {"login" => "forker"}}, {headRefOid: "not-a-sha"}, {headRefName: "-bad"}, {body: "x" * 131_073}].each do |bad|
        write_pr(base, head, **bad)
        direct_rejected(/pull_request/, **request)
      end
      write_pr(base, head)
      write_threads("ghp_" + "a" * 36)
      direct_rejected(/sensitive/, **request)
      write_threads
      File.write(File.join(@gh_state, "fail"), "1")
      direct_rejected(/pull_request/, **request)
    end
    refute File.exist?(@root)
  end

  private

  def direct(**fields) = Giraffe::Control.new(Giraffe::Config.load(@path)).call(JSON.parse(JSON.generate(fields)))

  def direct_rejected(pattern, error = Giraffe::Control::Refusal, **fields)
    assert_match pattern, assert_raises(error) { direct(**fields) }.message
  end

  def with_env(vars)
    saved = vars.keys.to_h { |key| [key, ENV[key]] }
    vars.each { |key, value| ENV[key] = value }
    yield
  ensure
    saved&.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  def setup_gh(origin = nil)
    bin, @gh_state = File.join(@dir, "bin"), File.join(@dir, "gh-state")
    [bin, @gh_state].each { |path| Dir.mkdir(path) }
    write_exec(File.join(bin, "gh"), <<~'SH')
      #!/bin/sh
      set -eu
      printf '%s\n' "$*" >> "$FAKE_GH_STATE/gh.log"
      [ ! -f "$FAKE_GH_STATE/fail" ] || { echo "gh unavailable" >&2; exit 1; }
      case "${1:-} ${2:-}" in
        "pr view") cat "$FAKE_GH_STATE/pr.json" ;;
        "api graphql") cat "$FAKE_GH_STATE/threads.json" ;;
        *) exit 2 ;;
      esac
    SH
    env = {"PATH" => "#{bin}:#{ENV['PATH']}", "FAKE_GH_STATE" => @gh_state}
    return env unless origin
    ssh = write_exec(File.join(bin, "fake-ssh"), <<~'SH')
      #!/bin/sh
      set -eu
      printf '%s\n' "$*" >> "$FAKE_SSH_LOG"
      case "$*" in *example/app.git*) exec git upload-pack "$FAKE_GIT_ORIGIN" ;; *) exit 2 ;; esac
    SH
    env.merge("FAKE_SSH_LOG" => (@ssh_log = File.join(@gh_state, "ssh.log")),
              "FAKE_GIT_ORIGIN" => origin, "GIT_SSH_COMMAND" => Shellwords.escape(ssh))
  end

  def write_exec(path, body)
    File.write(path, body)
    File.chmod(0o755, path)
    path
  end

  def write_pr(base, head, **overrides)
    payload = {
      "number" => 42, "state" => "OPEN", "url" => "https://github.com/example/app/pull/42",
      "title" => "Fix adopt PR flow", "body" => "Private PR body",
      "baseRefOid" => base, "headRefOid" => head, "baseRefName" => "main", "headRefName" => "feat/adopt",
      "isCrossRepository" => false, "headRepository" => {"name" => "app"}, "headRepositoryOwner" => {"login" => "example"},
      "comments" => [{"author" => {"login" => "alice"}, "body" => "Private comment", "createdAt" => "2026-12-14T10:00:00Z"}],
      "reviews" => [{"author" => {"login" => "bob"}, "body" => "Private review note", "state" => "CHANGES_REQUESTED", "submittedAt" => "2026-12-14T11:00:00Z"}]
    }.merge(overrides.transform_keys(&:to_s))
    File.write(File.join(@gh_state, "pr.json"), JSON.generate(payload))
  end

  def write_threads(*bodies)
    nodes = bodies.each_with_index.map do |body, i|
      {"id" => "T_#{i}", "isResolved" => false, "isOutdated" => false, "path" => "app.rb", "line" => 1,
       "comments" => {"totalCount" => 1, "nodes" => [{"body" => body, "updatedAt" => "2026-12-14T12:00:00Z", "author" => {"login" => "carol"}}]}}
    end
    File.write(File.join(@gh_state, "threads.json"), JSON.generate([{"data" => {"repository" => {"pullRequest" => {"reviewThreads" => {"nodes" => nodes}}}}}]))
  end
end
