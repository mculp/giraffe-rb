# frozen_string_literal: true

require_relative "support/harness_fixture"

class HarnessCommandDeadlineTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_command_deadline_covers_descendants_holding_pipes
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    assert_raises(Giraffe::Error) do
      command.capture([RbConfig.ruby, "-e", "fork { sleep 10 }; exit!"], cwd: tmp, timeout: 0.2)
    end
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - start, :<, 3
  end
end

class HarnessSpecDiscoveryTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  SPEC_PATHS = %w[spec/x_spec.rb tests/foo-bar_spec.rb engines/a/spec/x_spec.rb spec/x_test.rb test/x_test.rb tests/x_test.rb test/test_x.rb tests/nested/test_x.rb
       src/x.test.ts src/x.spec.mts src/x.test.mjs src/foo_test.ts __tests__/x.js cypress/e2e/x.cy.ts
       tests/test_x.py test_x.py tests/x_test.py pkg/x_test.go test/x_test.exs
       src/test/java/FooTest.java src/test/kotlin/FooTest.kt src/test/java/ABTest.java src/FooTests.java tests/XTest.php
       Tests/AppTests/FooTests.swift tests/x.rs].freeze
  APP_PATHS = %w[app.rb app/models/lab_test.rb lib/latest.py src/ABTest.java src/Contest.java tests/common/mod.rs test/support/boom.rb tests/conftest.py
       pharmacy.js scripts/foo_spec.rb lib/foo_spec.rb scripts/run_minitest_spec.rb].freeze

  def test_specs_are_recognised_by_each_languages_conventions
    SPEC_PATHS.each { |path| assert PrGraph::SpecAuditContract.spec_path?(path), "#{path} is a spec" }
    APP_PATHS.each { |path| refute PrGraph::SpecAuditContract.spec_path?(path), "#{path} is not a spec" }
  end
end

class HarnessWorktreeRecoveryTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_hook_failing_while_the_worktree_is_made_is_reported_and_the_worktree_made_again
    data = worktree_recovery_write_fixture
    runner, run = worktree_recovery_read_runner(data)
    worktree_recovery_assert_runner(run: run, runner: runner)
  end

  private def worktree_recovery_write_fixture
    File.write(File.join(repo, ".gitignore"), "generated/\n")
    commit_base("ignore generated")
    once = File.join(tmp, "failed-once")
    install_hook("if [ ! -e #{once} ]; then touch #{once} stray.txt; echo 'could not fetch gems' >&2; exit 1; fi\nmkdir -p generated && echo > generated/helper.rb")
    data = script
  end

  private def worktree_recovery_read_runner(data)
    data["build"][0]["writes"]["test/x_test.rb"] = %(require_relative "../generated/helper"; #{pinning_spec})
    data["spec_audit"] = [audit_of("test/x_test.rb:1")]
    runner = Giraffe::Runners::Scripted.new(data)
    run = start_with_spec
    [runner, run]
  end

  private def worktree_recovery_assert_runner(run:, runner:)
    assert_match(/could not fetch gems/, assert_raises(Giraffe::Error) { execute(run, data: runner) }.message)
    execute(run, data: runner)
    assert_equal "draft_pr", run.state["status"]
    assert_equal 1, runner.calls.count { |call| call[:step] == "build" }, "BUILD is not paid to work in a half-made checkout"
    refute File.exist?(File.join(run.directory, "worktree/stray.txt"))
  end

  def test_only_this_runs_own_unfinished_worktree_is_made_again
    path, options = worktree_recovery_read_path
    elsewhere = worktree_recovery_assert_path(options: options, path: path)
    inside = assert_inside(elsewhere: elsewhere, options: options)
    assert_options(options: options, inside: inside)
  end

  private def worktree_recovery_read_path
    path = File.join(tmp, "tree")
    options = {repo: repo, path: path, base: "origin/main"}
    git.worktree(**options, branch: "run-a")
    git.call(repo, "worktree", "lock", path)
    [path, options]
  end

  private def worktree_recovery_assert_path(options:, path:)
    assert_equal "run-a", git.call(git.worktree(**options, branch: "run-a")["path"], "branch", "--show-current")
    assert_match(/another branch/, assert_raises(Giraffe::Error) { git.worktree(**options, branch: "run-b") }.message)
    assert File.directory?(path), "someone else's worktree stays"
    elsewhere = File.join(tmp, "plain")
  end

  private def assert_inside(elsewhere:, options:)
    Dir.mkdir(elsewhere)
    assert_raises(Giraffe::Error) { git.worktree(**options, path: elsewhere, branch: "run-a") }
    inside = File.join(repo, "inside")
    Dir.mkdir(inside)
    inside
  end

  private def assert_options(options:, inside:)
    assert_match(/unexpected existing worktree/, assert_raises(Giraffe::Error) { git.worktree(**options, path: inside, branch: "main") }.message)
    assert File.directory?(inside)
  end

  def test_another_repositorys_worktree_is_not_removed
    path = read_path_for_another_repositorys_worktree_not
    assert_path_for_another_repositorys_worktree_not(path)
  end

  private def read_path_for_another_repositorys_worktree_not
    other = File.join(tmp, "other")
    command.run!(["git", "clone", "-q", origin, other], cwd: tmp)
    path = File.join(tmp, "theirs")
    git.call(other, "worktree", "add", "-b", "run-a", path, "origin/main")
    path
  end

  private def assert_path_for_another_repositorys_worktree_not(path)
    error = assert_raises(Giraffe::Error) { git.worktree(repo: repo, path: path, branch: "run-a", base: "origin/main") }
    assert_match(/another repository/, error.message)
    assert File.directory?(path)
  end
end

class HarnessCheckoutHooksTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_checkouts_give_a_hook_time_and_none_of_the_harness_credentials
    seen, command = read_seen
    env = assert_env(command: command, seen: seen)
    assert_env_for_checkouts_give_hook_time(env)
  end

  private def read_seen
    seen = File.join(tmp, "hook-env.txt")
    install_hook("env >> #{seen}")
    ENV["ANTHROPIC_API_KEY"] = "controller-credential"
    command = CheckoutCommand.new(Giraffe::Command.new)
    [seen, command]
  end

  private def assert_env(command:, seen:)
    git = Giraffe::Git.new(command: command)
    git.worktree(repo: repo, path: File.join(tmp, "tree"), branch: "run-a", base: "origin/main")
    git.at_commit(repo, sha: self.git.head(repo)) { |_tree| nil }
    assert_equal [600, 600], command.timeouts
    env = File.read(seen)
  end

  private def assert_env_for_checkouts_give_hook_time(env)
    refute_includes env, "ANTHROPIC_API_KEY"
    assert_includes env, "PATH="
  end

  def test_proof_checkout_whose_hook_fails_reports_it_and_leaves_nothing_registered
    assert_proof_checkout_whose
    refute_includes git.call(repo, "worktree", "list"), "giraffe-proof-"
  end

  private def assert_proof_checkout_whose
    install_hook("echo 'bundle install failed' >&2; exit 1")
    ran = false
    error = assert_raises(Giraffe::Error) { git.at_commit(repo, sha: git.head(repo)) { |_tree| ran = true } }
    assert_match(/bundle install failed/, error.message)
    refute ran
  end

  def test_proof_checkout_of_a_missing_commit_reports_that
    error = assert_raises(Giraffe::Error) { git.at_commit(repo, sha: "0" * 40) { |_tree| flunk "there is nothing to check out" } }
    assert_match(/invalid reference/, error.message)
  end

  def test_tail_of_command_output_is_short_and_keeps_its_lines
    assert_equal "a\nb", Giraffe::Command.tail("  a\nb\n")
    assert_equal "x" * 999 + "z", Giraffe::Command.tail("y" * 5 + "x" * 999 + "z")
  end
end

class HarnessWorktreeCleanupTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_read_only_directory_left_in_a_proof_checkout_does_not_stop_the_run
    leftover = nil
    git.at_commit(repo, sha: git.head(repo)) { |tree| leftover = protect_cache(tree) }
    refute File.exist?(leftover)
  end

  private def protect_cache(tree)
    cache = File.join(tree, "cache/ro")
    FileUtils.mkdir_p(cache)
    File.write(File.join(cache, "x"), "")
    File.chmod(0o500, cache)
    tree
  end
end

class HarnessCommandOutputTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_repository_listing_past_the_command_limit_is_not_a_failure
    assert_repository_listing_past
    command_output_assert_head
  end

  private def assert_repository_listing_past
    long = File.join(*Array.new(3) { |n| n.to_s * 200 })
    FileUtils.mkdir_p(File.join(repo, long))
    2_500.times { |n| File.write(File.join(repo, long, "#{n}_#{'f' * 190}.rb"), "") }
    git.commit(repo, message: "many files")
    assert_operator git.call(repo, "ls-files", "--stage").bytesize, :>, Giraffe::Command::LIMIT
  end

  private def command_output_assert_head
    assert_equal git.head(repo), git.fingerprint(repo)["head"]
    assert_includes git.tracked_paths(repo), "app.rb"
  end

  def test_writer_rewriting_a_big_file_is_billed_and_goes_on
    lines, data = read_lines
    run = command_output_start_run(data: data, lines: lines)
    assert_writer_rewriting_big(run)
  end

  private def read_lines
    lines = Array.new(30_000) { |n| "base line #{n} #{'x' * 60}\n" }.join
    File.write(File.join(repo, "package-lock.json"), lines)
    commit_base("a lock file")
    data = script
    [lines, data]
  end

  private def command_output_start_run(data:, lines:)
    data["build"][0]["writes"]["package-lock.json"] = lines.gsub("base", "next")
    data["build"][0]["cost_usd"] = 0.4
    run = start
    execute(run, data: data)
    run
  end

  private def assert_writer_rewriting_big(run)
    assert_equal "draft_pr", run.state["status"]
    assert_in_delta 0.4, spent(run)
  end

  def test_diff_too_big_for_a_prompt_reaches_the_model_as_a_summary
    assert_diff_too_big
    assert_diff_too_big_for_diff_too_big_for
  end

  private def assert_diff_too_big
    data = script
    data["build"][0]["writes"]["fixtures/snapshot.json"] = %("row": "#{'x' * 60}",\n) * 40_000
    run = start
    execute(run, data: data)
    assert_equal "draft_pr", run.state["status"]
  end

  private def assert_diff_too_big_for_diff_too_big_for
    prompt = runner.calls.find { |call| call[:step] == "review" }[:prompt]
    assert_includes prompt, "too large to include"
    assert_includes prompt, "fixtures/snapshot.json"
    assert_operator prompt.bytesize, :<, 100_000
  end

  def test_command_past_its_limits_says_which_command
    assert_match(/-e timed out/, assert_raises(Giraffe::CommandLimit) { command.capture([RbConfig.ruby, "-e", "sleep 30"], cwd: tmp, timeout: 0.2) }.message)
    noisy = [RbConfig.ruby, "-e", 'print "x" * 50']
    assert_match(/-e output exceeds 10 bytes/, assert_raises(Giraffe::CommandLimit) { command.capture(noisy, cwd: tmp, limit: 10) }.message)
  end
end
