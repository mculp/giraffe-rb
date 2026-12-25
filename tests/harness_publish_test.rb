# frozen_string_literal: true

require_relative "support/harness_fixture"

class HarnessPublishHooksTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_publishing_runs_no_push_hook
    ran, run = read_ran
    assert_ran(run: run, ran: ran)
  end

  private def read_ran
    ran = File.join(tmp, "pre-push-ran")
    install_hook("touch #{ran}", name: "pre-push")
    run = start
    execute(run)
    [ran, run]
  end

  private def assert_ran(run:, ran:)
    assert_equal "draft_pr", run.state["status"]
    refute File.exist?(ran)
  end
end

class HarnessPublishFinalizationTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_orca_can_finalize_a_recorded_publish_after_the_writer_stops
    run = assert_orca_can_finalize
    control, observe, snapshot = publish_finalization_assert_publication(run)
    history = publish_finalization_assert_actions(snapshot: snapshot, run: run, observe: observe)
    publish_finalization_assert_snapshot(snapshot: snapshot, run: run, control: control, observe: observe)
    assert_actions_for_orca_can_finalize_recorded(history: history, run: run, observe: observe)
  end

  private def assert_orca_can_finalize
    require_relative "../lib/giraffe/control"
    run = start
    crash_at_publish_checkpoint(run)
    assert_raises(Crash) { execute(run) }
    run
  end

  private def publish_finalization_assert_publication(run)
    control = Giraffe::Control.new(run.config)
    observe = -> { control.call("action" => "observe", "id" => run.id).fetch("run") }
    snapshot = observe.call
    assert_equal 12, snapshot.dig("publication", "number")
    [control, observe, snapshot]
  end

  private def publish_finalization_assert_actions(snapshot:, run:, observe:)
    assert_equal ["resume"], snapshot["actions"]
    assert_raises(Giraffe::Error) { run.cancel }
    run.lock { assert_empty observe.call["actions"] }
    history = run.events
  end

  private def publish_finalization_assert_snapshot(snapshot:, run:, control:, observe:)
    request = {"action" => "resume", "revision" => snapshot["revision"], "request_id" => SecureRandom.uuid, "id" => run.id}
    assert_equal "accepted", control.call(request)["status"]
    Timeout.timeout(20) do
      sleep 0.02 until Giraffe::Run.load(run.path).state["status"] == "draft_pr" && observe.call["actions"] == ["promote"]
    end
  end

  private def assert_actions_for_orca_can_finalize_recorded(history:, run:, observe:)
    assert_equal history, run.events
    assert_equal ["promote"], observe.call["actions"]
    assert_equal 1, github.calls.length
  end
end

class HarnessPublishRequestTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_publishing_hands_github_what_the_run_names_and_the_model_wrote
    run, tree, body = publish_request_read_tree
    publish_request_assert_body(tree: tree, run: run, body: body)
    publish_request_assert_tree(tree: tree, run: run)
  end

  private def publish_request_read_tree
    run = start(pr_base: "develop")
    execute(run)
    tree = File.join(run.directory, "worktree")
    body = script["pr_body"][0]
    [run, tree, body]
  end

  private def publish_request_assert_body(tree:, run:, body:)
    assert_equal [{repo: "example/app", worktree: tree, base: "develop", head: "giraffe/#{run.id}", title: body["title"],
                   body_file: File.join(run.directory, "pr-body.md")}], github.calls
    assert_equal "<!-- giraffe:summary:start -->\n#{body['body']}\n<!-- giraffe:summary:end -->", File.read(github.calls[0][:body_file])
    assert_equal 0o600, File.stat(github.calls[0][:body_file]).mode & 0o777
  end

  private def publish_request_assert_tree(tree:, run:)
    assert_equal [{"ticket" => ticket, "diff" => git.diff(tree, base: run.state.dig("runtime", "base_sha")), "verification" => kept_artifact(run, family: "verification"),
                   "ui_proof_pending" => false}], inputs_of_calls_to("pr_body")
    published = run.coordinator.snapshot["artifacts"].find { |row| row["family"] == "publish_manifest" }
    assert_equal ["external_service", git.head(tree)], published.values_at("perspective", "candidate_sha")
  end

  # VERIFY could not read it. The first description has a command that nobody can run.
  def test_a_description_that_does_not_show_what_the_ticket_asks_of_it_is_refused
    execute(start, data: asking_for("an example of the command"))
    assert_equal [{"in" => "body", "what" => "an example of the command"}], inputs_of_calls_to("pr_body").last["text_has_to_show"]
    assert_includes calls_to("pr_body").last[:prompt], "an exact passage that shows in the body: an example of the command"
    assert_includes File.read(github.calls[0][:body_file]), "`app.rb\n--say-hi`"
  end

  private def asking_for(note)
    data = script
    data["audit"][0]["clauses"][0]["evidence"] << {"ref" => "pull request description", "note" => note}
    texts = ["app.rb --say_hi", "app.rb\n--say-hi"].map { |command| {"title" => "Greet with app.rb --say-hi", "body" => "Run `#{command}`."} }
    data.merge("pr_body" => texts.map { |text| pull_request_response.merge(text, "quotes" => ["Run app.rb --say-hi"]) })
  end

  def test_the_pull_request_text_is_asked_for_knowing_that_ui_proof_is_pending
    runner, run = publish_request_read_runner
    assert_ui_proof_pending(run: run, runner: runner)
  end

  private def publish_request_read_runner
    data = script
    data["plan"][0]["ui"] = true
    runner = Giraffe::Runners::Scripted.new(data)
    run = start
    [runner, run]
  end

  private def assert_ui_proof_pending(run:, runner:)
    execute(run, data: runner)
    run.answer(run.state["questions"].first["id"], text: "All of it is on the screen")
    execute(run, data: runner)
    assert_equal "draft_pr", run.state["status"]
    assert_equal [true], inputs_of_calls_to("pr_body").map { |inputs| inputs["ui_proof_pending"] }
  end
end

class HarnessPublicationLinkTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_observation_cannot_turn_an_enterprise_pr_into_a_github_com_link
    observed = read_observed
    assert_publication_for_observation_cannot_turn_enterprise(observed)
  end

  private def read_observed
    @github = github_answering { |manifest| manifest["pull_request"]["url"] = "https://code.example.org/example/app/pull/12" }
    run = start
    execute(run)
    observed = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
  end

  private def assert_publication_for_observation_cannot_turn_enterprise(observed)
    assert_equal "draft_pr", observed["status"]
    assert_equal 12, observed.dig("publication", "number")
    assert_equal false, observed.dig("publication", "github_com")
    refute_includes JSON.generate(observed), "code.example.org"
  end
end

class HarnessPublicationAuthorityTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_publish_status_requires_the_current_candidates_event_and_closed_attempt
    run, original = read_original
    observed = publication_authority_assert_observed(run)
    publication_authority_assert_candidate_sha(observed: observed, run: run)
    publication_authority_assert_original(run: run, original: original)
    assert_original_for_publish_status_requires_current(run: run, original: original)
  end

  private def read_original
    require_relative "../lib/giraffe/control"
    run = start
    execute(run)
    original = File.read(run.path)
    [run, original]
  end

  private def publication_authority_assert_observed(run)
    events = run.events
    events.find { |e| e["e"] == "publish" }["candidate_sha"] = "a" * 40
    File.write(run.path, events.map { |e| JSON.generate(e) + "\n" }.join)
    observed = assert_unconfirmed_publication(run)
  end

  private def publication_authority_assert_candidate_sha(observed:, run:)
    node = observed["nodes"].find { |n| n["id"] == "PUBLISH" }
    assert_equal "unconfirmed", node["status"]
    assert_equal "closed", node["attempts"].last["state"], "the recorded attempt remains available for diagnosis"
    assert_equal "a" * 40, observed["events"].find { |e| e["e"] == "publish" }["candidate_sha"]
    run.update(status: "paused")
  end

  private def publication_authority_assert_original(run:, original:)
    assert_raises(Giraffe::Error) { execute(run, data: {}) }
    assert_equal "paused", run.state["status"]
    assert_empty runner.calls
    run.update(status: "draft_pr")
    File.write(run.path, original.lines[0...-1].join)
  end

  private def assert_original_for_publish_status_requires_current(run:, original:)
    assert_unconfirmed_publication(run)
    File.write(run.path, original)
    assert_equal "draft_pr", cli("status", run.path)["status"]
    assert_equal 1, github.calls.size
  end
end

class HarnessPublicationRefusalTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_publication_that_is_not_a_draft_of_this_repository_is_not_recorded_or_finished
    run = start
    assert_publication_not_draft_for_publication_not_draft_this(run)
  end

  private def assert_publication_not_draft_for_publication_not_draft_this(run)
    {"publication did not produce a draft PR" => ->(manifest) { manifest["pull_request"]["is_draft"] = false },
     "publication returned a different repository" => ->(manifest) { manifest["repository"]["name_with_owner"] = "someone/else" }}.each do |message, change|
      publication_refusal_assert_family(change: change, message: message, run: run)
    end
    assert_publication_not_draft(run)
  end

  private def publication_refusal_assert_family(change:, message:, run:)
    @github = github_answering(&change)
    assert_equal message, assert_raises(Giraffe::Error) { execute(run) }.message
    assert_equal "paused", run.state["status"]
    refute run.coordinator.snapshot["artifacts"].any? { |row| row["family"] == "publish_manifest" }, message
  end

  private def assert_publication_not_draft(run)
    @github = github_answering { |manifest| manifest["repository"]["name_with_owner"] = "Example/App" }
    execute(run)
    assert_equal "draft_pr", run.state["status"], "a repository is the same whatever its case"
  end
end

class HarnessPublishReconciliationTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_a_publish_that_stopped_after_its_pull_request_existed_finishes_only_if_github_still_says_so
    run, changes = assert_changes
    changes.each do |now|
      assert_now(now: now, run: run)
    end
    assert_changes_for_publish_stopped_pull_request(run: run, changes: changes)
  end

  private def assert_now(now:, run:)
    github.now = now
    error = assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(run.path)) }
    assert_equal "published PR changed during recovery", error.message, now.inspect
  end

  private def assert_changes
    run = assert_publish_stopped_pull
    changes = assert_publication_for_publish_stopped_pull_request(run)
    [run, changes]
  end

  private def assert_changes_for_publish_stopped_pull_request(run:, changes:)
    observed = assert_observed_for_publish_stopped_pull_request(run)
    assert_publication_with_number(observed: observed, changes: changes)
  end

  private def assert_publish_stopped_pull
    @github = RecoveryGitHub.new
    run = start
    crash_as_attempt_finishes(run, node: "PUBLISH")
    assert_raises(Crash) { execute(run) }
    run
  end

  private def assert_publication_for_publish_stopped_pull_request(run)
    pending = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
    assert_nil pending["publication"], "a saved response alone does not complete Publish"
    changes = [{"head_sha" => "f" * 40}, {"is_draft" => false}, {"state" => "closed"}, {"id" => "pr-2"},
               {"number" => 13}, {"base_ref" => "unexpected"}, {"head_ref" => "other-branch"}]
  end

  private def assert_observed_for_publish_stopped_pull_request(run)
    github.now = {}
    resumed = Giraffe::Run.load(run.path)
    execute(resumed)
    assert_equal "draft_pr", resumed.state["status"]
    observed = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
  end

  private def assert_publication_with_number(observed:, changes:)
    assert_equal 12, observed.dig("publication", "number")
    assert_equal 1, github.calls.length, "the pull request is not published again"
    assert_equal [["example/app", 12]] * (changes.size + 1), github.asked, "each resume asked GitHub about the pull request the first one made"
  end
end

class HarnessPublishReplayTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_replay_checks_github_even_after_the_publish_result_was_written
    run, changes = assert_changes_for_replay_checks_github_even_3
    assert_changes_for_replay_checks_github_even_4(run: run, changes: changes)
  end

  private def assert_changes_for_replay_checks_github_even_3
    run, changes = assert_changes_for_replay_checks_github_even
    changes.each do |change|
      assert_change_for_replay_checks_github_even(change: change, run: run)
    end
    [run, changes]
  end

  private def assert_changes_for_replay_checks_github_even_4(run:, changes:)
    repositories = read_repositories
    repositories.each do |change|
      assert_change(change: change, run: run)
    end
    assert_changes_for_replay_checks_github_even_2(run: run, changes: changes, repositories: repositories)
  end

  private def assert_change(change:, run:)
    github.repository_now = change
    assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(run.path)) }
    assert_unpublished(run)
  end

  private def assert_change_for_replay_checks_github_even(change:, run:)
    github.now = change
    assert_raises(Giraffe::Error) { execute(Giraffe::Run.load(run.path)) }
    assert_unpublished(run)
  end

  private def assert_changes_for_replay_checks_github_even
    run, original_emit_many = read_original_emit_many
    assert_original_emit_many(run: run, original_emit_many: original_emit_many)
    changes = publish_replay_assert_node(run)
    [run, changes]
  end

  private def assert_changes_for_replay_checks_github_even_2(run:, changes:, repositories:)
    resumed = publish_replay_read_resumed(run)
    publish_replay_assert_resumed(resumed: resumed, changes: changes, repositories: repositories)
  end

  private def read_original_emit_many
    @github = RecoveryGitHub.new
    run = start
    # The result is durable, but the publish and node-done events have not been appended.
    original_emit_many = run.store.event_log.method(:emit_many)
    [run, original_emit_many]
  end

  private def assert_original_emit_many(run:, original_emit_many:)
    run.store.event_log.define_singleton_method(:emit_many) do |path, payloads:, **options|
      raise Crash if payloads.any? { |row| row["e"] == "publish" }
      original_emit_many.call(path, payloads: payloads, **options)
    end
    assert_raises(Crash) { execute(run) }
  end

  private def publish_replay_assert_node(run)
    partial = run.coordinator.check(offline: true).dig("recovery", "partial_results")
    assert_equal ["PUBLISH"], partial.map { |row| row["node"] }
    # A successful retry must not need even a working push destination.
    git.call(repo, "remote", "set-url", "--push", "origin", File.join(tmp, "unavailable.git"))
    changes = [{"state" => "closed"}, {"base_ref" => "other"}, Giraffe::Error.new("GitHub offline")]
  end

  private def read_repositories
    github.now = {}
    repositories = [{"id" => "other"}, {"name_with_owner" => "elsewhere/app"}]
  end

  private def publish_replay_read_resumed(run)
    github.repository_now = {}
    github.now = {"updated_at" => "2026-11-01T00:00:00Z"}
    resumed = Giraffe::Run.load(run.path)
    execute(resumed)
    resumed
  end

  private def publish_replay_assert_resumed(resumed:, changes:, repositories:)
    assert_equal "draft_pr", resumed.state["status"]
    assert_equal [12], resumed.events.select { |row| row["e"] == "publish" }.map { |row| row["pr"] }
    assert_equal [["example/app", 12]] * (changes.size + repositories.size + 1), github.asked
    assert_equal 1, github.calls.length
    assert_empty runner.calls
  end
end
