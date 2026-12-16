# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "open3"
require_relative "../lib/giraffe/landing"

# Real repositories: a bare origin, a checkout that lands, and another that moves main underneath it.
require_relative "support/control_landing_fixture"

class LandingTest < Minitest::Test
  include ControlLandingFixture

  def test_a_commit_on_top_of_main_lands
    sha = commit(work, file: "a.txt", text: "a\n", message: "CHUNKY-1 add a")
    result = landing.land(work, sha: sha)
    assert result.landed?
    assert_equal sha, origin_main
  end

  def test_a_commit_cut_from_an_older_main_is_behind_and_nothing_moves
    moved = advance_origin
    sha = commit(work, file: "a.txt", text: "a\n", message: "CHUNKY-1 add a")
    result = landing.land(work, sha: sha)
    assert_main_stayed_at(result: result, moved: moved)
  end

  private def assert_main_stayed_at(result:, moved:)
    assert result.behind?
    assert_equal moved, result.base_sha
    assert_equal moved, origin_main
  end

  private def advance_origin
    other = clone("other")
    moved = commit(other, file: "b.txt", text: "b\n", message: "CHUNKY-2 add b")
    sh(other, "git", "push", "-q", "origin", "HEAD:main")
    moved
  end
end

class RebaseLandingTest < Minitest::Test
  include ControlLandingFixture

  def test_a_rebased_commit_lands_after_main_moved
    move_origin_forward
    commit(work, file: "a.txt", text: "a\n", message: "CHUNKY-1 add a")
    rebased = landing.rebase(work)
    assert_rebased_result(rebased)
  end

  private def assert_rebased_result(rebased)
    assert landing.land(work, sha: rebased).landed?
    assert_equal rebased, origin_main
    assert_equal "CHUNKY-1 add a", sh(work, "git", "log", "-1", "--format=%s", rebased)
  end

  private def move_origin_forward
    other = clone("other")
    commit(other, file: "b.txt", text: "b\n", message: "CHUNKY-2 add b")
    sh(other, "git", "push", "-q", "origin", "HEAD:main")
  end

  def test_a_conflicting_rebase_raises_and_leaves_the_work_alone
    push_conflicting_change
    mine = commit(work, file: "README.md", text: "mine\n", message: "CHUNKY-1 change readme")
    assert_raises(Giraffe::Error) { landing.rebase(work) }
    assert_equal mine, sh(work, "git", "rev-parse", "HEAD")
    assert_empty sh(work, "git", "status", "--porcelain")
  end

  private def push_conflicting_change
    other = clone("other")
    commit(other, file: "README.md", text: "theirs\n", message: "CHUNKY-2 change readme")
    sh(other, "git", "push", "-q", "origin", "HEAD:main")
  end
end

class LandingPushSafetyTest < Minitest::Test
  include ControlLandingFixture

  def test_a_push_hook_never_runs
    install_push_hook
    sha = commit(work, file: "a.txt", text: "a\n", message: "CHUNKY-1 add a")
    assert landing.land(work, sha: sha).landed?
    refute File.exist?(File.join(tmp, "hook-ran"))
  end

  private def install_push_hook
    hook = File.join(work, ".git", "hooks", "pre-push")
    File.write(hook, "#!/bin/sh\ntouch #{File.join(tmp, 'hook-ran')}\nexit 1\n")
    File.chmod(0o755, hook)
  end

  def test_main_already_at_the_commit_is_landed_without_a_push
    assert landing.land(work, sha: origin_main).landed?
  end
end
