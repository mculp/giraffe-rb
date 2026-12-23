# frozen_string_literal: true

require_relative "support/harness_fixture"

# A ui ticket pauses for a person to look only when the candidate can have changed a screen.
class VerifyScreenScopeTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  PANEL = {"screen_check_paths" => ["panel/**"]}.freeze
  BACKEND = {"lib/observer/artifact.rb" => "ARTIFACT = 1\n", "tests/support/artifact.rb" => "HELPER = 1\n",
             "docs/orca.md" => "Private results are withheld.\n"}.freeze

  def test_the_first_candidate_is_not_paused_when_no_changed_file_matches
    run = verify_ui({}, **PANEL)
    assert_equal ["draft_pr", 1], [run.state["status"], calls_to("audit").length]
    assert_skip_recorded(run)
  end

  def test_the_auditor_and_the_journal_are_told_why_nobody_looked
    run = verify_ui({}, **PANEL)
    assert_equal verification_of(run)["screen_check_provenance"], inputs_of_calls_to("audit").first["screen_check_provenance"]
    notes = run.events.filter_map { |event| event["note"] if event["phase"] == "partial" && event["node"] == "VERIFY" }
    assert_equal ["Screen look skipped · no file changed since the base matches screen_check_paths (panel/**)"], notes
  end

  def test_a_candidate_that_changes_a_file_deep_under_a_configured_path_pauses
    assert_paused_to_look verify_ui({"panel/deep/er/view.mjs" => "export {}
  "}, **PANEL)
  end

  def test_without_screen_check_paths_a_ui_ticket_always_pauses
    assert_paused_to_look verify_ui({})
    assert_paused_to_look verify_ui({}, screen_check_paths: [])
  end

  def test_without_screen_check_paths_a_backend_only_candidate_is_not_paused
    run = verify_backend(BACKEND)
    assert_equal ["draft_pr", 1], [run.state["status"], calls_to("audit").length]
    assert_backend_skip_recorded(run)
  end

  def test_without_screen_check_paths_one_file_that_may_draw_a_screen_pauses
    assert_paused_to_look verify_backend("lib/artifact.rb" => "ARTIFACT = 1\n", "lib/report_view/summary.rb" => "SUMMARY = 1\n")
  end

  def test_a_backend_only_candidate_still_owes_the_screenshots_its_screen_checks_promise
    run = start(checks: [["true"]], screen_checks: [["true"]])
    assert_raises(Giraffe::Error) { execute(run, data: backend_script("lib/artifact.rb" => "ARTIFACT = 1\n")) }
    assert_match(/no screenshot/, verification_of(run)["reason"])
  end

  def test_moving_a_screen_file_out_of_the_configured_paths_pauses
    add_to_base("panel/view.mjs", content: "export const view = 'a view with enough text to be seen as a rename'\n")
    assert_paused_to_look verify_ui(->(cwd) { FileUtils.mv(File.join(cwd, "panel/view.mjs"), File.join(cwd, "view.mjs")) }, **PANEL)
  end

  # A skip is not a look: the first candidate that does change a screen still needs one.
  def test_a_later_candidate_that_changes_a_screen_pauses
    run = start(**PANEL).tap { |started| execute(started, data: repaired_panel_script) }
    assert_paused_to_look(run)
    assert_equal [2, 1], [calls_to("build").length, calls_to("audit").length]
  end

  def test_a_ticket_not_marked_ui_records_no_skip
    run = start(**PANEL).tap { |started| execute(started) }
    refute verification_of(run).key?("screen_check_provenance")
  end

  private

  def ui_script(change)
    data = script
    data["triage"][0]["ui"] = true
    entry = data["build"][0]
    data["build"] = [change.is_a?(Proc) ? ->(request) { entry.tap { change.call(request[:cwd]) } } : entry.merge("writes" => entry["writes"].merge(change))]
    data
  end

  def backend_script(writes) = ui_script({}).tap { |data| data["build"][0]["writes"] = writes }
  def verify_backend(writes) = start(checks: [["true"]]).tap { |run| execute(run, data: backend_script(writes)) }

  def repaired_panel_script
    data = ui_script({})
    data["build"] << {"output" => {"questions" => [], "summary" => "Adjust panel"}, "writes" => {"panel/view.mjs" => "export {}\n"}}
    data.merge("audit" => [unmet_audit(data), data["audit"][0]], "review" => data["review"] * 2)
  end

  def verify_ui(change, **settings) = start(**settings).tap { |run| execute(run, data: ui_script(change)) }

  def add_to_base(path, content:)
    FileUtils.mkdir_p(File.dirname(File.join(repo, path)))
    File.write(File.join(repo, path), content)
    commit_base("Add #{path}")
  end

  def assert_paused_to_look(run)
    candidate = git.head(build_worktree(run))
    assert_equal ["waiting_for_answers", ["look-#{candidate}"]], [run.state["status"], run.state["questions"].map { |question| question["id"] }]
  end

  def assert_backend_skip_recorded(run)
    provenance = verification_of(run).fetch("screen_check_provenance")
    assert_match(/\Aonly backend Ruby under lib/, provenance["skipped_reason"])
    assert_equal [nil, run.state.dig("runtime", "base_sha"), git.head(build_worktree(run))],
                 provenance.values_at("screen_check_paths", "compared_from_sha", "compared_to_sha")
  end

  def assert_skip_recorded(run)
    provenance = verification_of(run).fetch("screen_check_provenance")
    assert_equal "no file changed since the base matches screen_check_paths (panel/**)", provenance["skipped_reason"]
    assert_equal [["panel/**"], run.state.dig("runtime", "base_sha"), git.head(build_worktree(run))],
                 provenance.values_at("screen_check_paths", "compared_from_sha", "compared_to_sha")
  end
end

class ConfiguredViewPathsTest < Minitest::Test
  ViewPaths = Giraffe::Steps::Verify::ViewPaths
  SCREENS = ["panel/view.mjs", "panel/a/b.mjs", "panel/.hidden/view.mjs", "panel/caf\u00e9.mjs"].freeze

  def test_real_diffs_of_any_file_name_under_the_path_count
    in_repo do |dir, git|
      shas = [*SCREENS, "server.mjs"].map { |path| commit(dir, git: git, path: path) }
      paths = ViewPaths.new(patterns: ["panel/**"])
      assert_equal [true, true, true, false], shas.each_cons(2).map { |from, to| paths.any_changed?(git: git, worktree: dir, from: from, to: to) }
    end
  end

  def test_a_package_may_name_its_paths_from_the_git_root_or_from_itself
    ["panel/**", "./panel/**", "apps/web/panel/**"].each do |pattern|
      paths = ViewPaths.configured({"screen_check_paths" => [pattern], "repo_subdir" => "apps/web"}, mode: "human_look")
      assert_equal [true, false], [paths.view_file?("apps/web/panel/a/b.mjs"), paths.view_file?("apps/api/server.mjs")], pattern
    end
  end

  def test_only_ruby_that_draws_nothing_tests_and_docs_are_backend
    in_repo do |dir, git|
      shas = ["lib/a.rb", "lib/deep/b.rb", "tests/b_test.rb", "docs/orca.md", "app/models/b.rb"].map { |path| commit(dir, git: git, path: path) }
      assert_equal [true, true, true, false], shas.drop(1).map { |sha| backend_only?(dir, git: git, from: shas.first, to: sha) }
    end
  end

  def test_a_file_that_may_draw_a_screen_is_not_backend
    in_repo do |dir, git|
      paths = ["lib/a.rb", "lib/report_view.rb", "lib/report_view/summary.rb", "lib/ui/hood.rb", "lib/html_page.rb", "lib/page.css", "panel/view.mjs"]
      shas = paths.map { |path| commit(dir, git: git, path: path) }
      assert_equal [false] * 6, shas.each_cons(2).map { |from, to| backend_only?(dir, git: git, from: from, to: to) }
    end
  end

  def test_an_empty_or_unreadable_diff_is_not_backend
    in_repo do |dir, git|
      sha = commit(dir, git: git, path: "lib/a.rb")
      assert_equal [false, false], [sha, "0" * 40].map { |from| backend_only?(dir, git: git, from: from, to: sha) }
    end
  end

  def test_recursive_globs_inside_braces_reach_every_depth
    paths = ViewPaths.new(patterns: ["{panel/**,ui/*.css}"])
    assert_equal [true, true, false], ["panel/a/b/c.mjs", "ui/a.css", "ui/a/b.css"].map { |path| paths.view_file?(path) }
  end

  private

  def backend_only?(dir, **range) = ViewPaths.new.backend_only?(worktree: dir, **range)

  def in_repo
    Dir.mktmpdir do |dir|
      yield dir, new_repository(dir)
    end
  end

  def new_repository(dir)
    Giraffe::Git.new.tap do |git|
      git.call(dir, "init", "-q", "-b", "main")
      {"user.name" => "Giraffe Test", "user.email" => "giraffe@example.test"}.each { |key, value| git.call(dir, "config", key, value) }
    end
  end

  def commit(dir, git:, path:)
    FileUtils.mkdir_p(File.dirname(File.join(dir, path)))
    File.write(File.join(dir, path), "export {}\n")
    git.commit(dir, message: "Add #{path}")
    git.head(dir)
  end
end
