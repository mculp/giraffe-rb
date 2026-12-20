# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "open3"
require "fileutils"
require_relative "../lib/giraffe/git"

# A real repository with a sibling main worktree and a run worktree on its own branch.
class ScopeFixture
  BRANCH = "giraffe/test-run"
  ENVIRONMENT = {"GIT_CONFIG_GLOBAL" => File::NULL, "GIT_CONFIG_SYSTEM" => File::NULL, "GIT_AUTHOR_NAME" => "t", "GIT_COMMITTER_NAME" => "t",
                 "GIT_AUTHOR_EMAIL" => "t@example.invalid", "GIT_COMMITTER_EMAIL" => "t@example.invalid"}.freeze

  attr_reader :root, :main, :run_dir

  def initialize
    @root = File.realpath(Dir.mktmpdir("ws-scope"))
    @main = File.join(root, "main")
    @run_dir = File.join(root, "run")
    build
  end

  def cleanup = FileUtils.remove_entry(root)

  def snapshot = Giraffe::Git.new.writer_state(run_dir)

  def sh(dir, *args)
    out, err, status = Open3.capture3(ENVIRONMENT, "git", *args, chdir: dir)
    raise "git #{args.join(" ")}: #{err}" unless status.success?
    out.empty? ? "ok" : out
  end

  def commit(file, dir: main)
    File.write(File.join(dir, file), "x\n")
    sh(dir, "add", ".")
    sh(dir, "commit", "-m", file)
  end

  def tracking(name)
    sh(main, "config", "branch.#{name}.remote", "origin")
    sh(main, "config", "branch.#{name}.merge", "refs/heads/#{name}")
  end

  def write_worktree_config
    File.write(File.join(sh(run_dir, "rev-parse", "--absolute-git-dir").strip, "config.worktree"), "[user]\n\tname = x\n")
  end

  def swap_emails
    %w[a b].each { |name| sh(main, "config", "--add", "user.email", "#{name}@example.invalid") }
    path = File.join(File.expand_path(sh(main, "rev-parse", "--git-common-dir").strip, main), "config")
    snapshot.tap { File.write(path, File.read(path).sub(/(\temail = a@.*\n)(\temail = b@.*\n)/, "\\2\\1")) }
  end

  def add_hook
    dir = File.join(File.expand_path(sh(main, "rev-parse", "--git-common-dir").strip, main), "hooks")
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, "pre-commit"), "#!/bin/sh\n")
  end

  private

  def build
    origin = File.join(root, "origin.git")
    sh(root, "init", "--bare", "-b", "main", origin)
    sh(root, "init", "-b", "main", main)
    commit("a.txt")
    publish(origin)
  end

  def publish(origin)
    sh(main, "remote", "add", "origin", origin)
    sh(main, "push", "-u", "origin", "main")
    sh(main, "worktree", "add", "-b", BRANCH, run_dir)
  end
end

class WriterStateWorktreeScopeTest < Minitest::Test
  SIBLING = {
    "commit_on_main" => ->(fx) { fx.commit("b.txt") },
    "create_branch" => ->(fx) { fx.sh(fx.main, "branch", "other-branch") },
    "delete_branch" => ->(fx) { fx.sh(fx.main, "branch", "other-branch") && fx.sh(fx.main, "branch", "-D", "other-branch") },
    "unrelated_tracking" => ->(fx) { fx.tracking("other-branch") },
    "unrelated_dotted_tracking" => ->(fx) { fx.tracking("feature.x/y") },
    "push_and_fetch" => ->(fx) { fx.commit("b.txt") && fx.sh(fx.main, "push", "origin", "main") && fx.sh(fx.main, "fetch", "origin") }
  }.freeze

  KEYS = {"commit" => "refs", "reset" => "refs", "update_ref" => "refs", "tag" => "refs", "stash" => "refs", "push_head" => "refs",
          "hooks_path" => "config", "set_url" => "config", "alias" => "config", "own_tracking" => "config", "user_name" => "config",
          "config_worktree" => "config", "replace" => "refs", "hook" => "hooks", "switch_c" => "branch"}.freeze

  OUTSIDE = {
    "commit" => ->(fx) { fx.commit("c.txt", dir: fx.run_dir) },
    "reset" => ->(fx) { fx.sh(fx.run_dir, "reset", "--hard", fx.sh(fx.run_dir, "commit-tree", "HEAD^{tree}", "-m", "x").strip) },
    "switch_c" => ->(fx) { fx.sh(fx.run_dir, "switch", "-c", "elsewhere") },
    "update_ref" => ->(fx) { fx.commit("b.txt") && fx.sh(fx.run_dir, "update-ref", "refs/heads/#{ScopeFixture::BRANCH}", "main") },
    "tag" => ->(fx) { fx.sh(fx.run_dir, "tag", "t1") },
    "stash" => ->(fx) { File.write(File.join(fx.run_dir, "a.txt"), "changed\n") && fx.sh(fx.run_dir, "stash") },
    "user_name" => ->(fx) { fx.sh(fx.main, "config", "user.name", "someone") },
    "push_head" => ->(fx) { fx.sh(fx.run_dir, "push", "origin", "HEAD") },
    "hooks_path" => ->(fx) { fx.sh(fx.main, "config", "core.hooksPath", "/elsewhere") },
    "set_url" => ->(fx) { fx.sh(fx.main, "remote", "set-url", "origin", "/other") },
    "alias" => ->(fx) { fx.sh(fx.main, "config", "alias.x", "status") },
    "own_tracking" => ->(fx) { fx.sh(fx.main, "config", "branch.#{ScopeFixture::BRANCH}.remote", "origin") },
    "config_worktree" => ->(fx) { fx.write_worktree_config },
    "replace" => ->(fx) { fx.sh(fx.run_dir, "replace", "HEAD", fx.sh(fx.run_dir, "commit-tree", "HEAD^{tree}", "-m", "x").strip) },
    "hook" => ->(fx) { fx.add_hook }
  }.freeze

  SIBLING.each do |name, action|
    define_method("test_sibling_#{name}_leaves_snapshot_unchanged") do
      with_fixture { |fx| assert_equal(fx.snapshot, action.call(fx) && fx.snapshot) }
    end
  end

  OUTSIDE.each do |name, action|
    define_method("test_outside_#{name}_changes_snapshot") do
      with_fixture { |fx| assert_includes changed_keys(fx, &action), KEYS.fetch(name) }
    end
  end

  def test_reordering_repeated_settings_changes_snapshot
    with_fixture do |fx|
      before = fx.swap_emails
      refute_equal before["config"], fx.snapshot["config"]
    end
  end

  def changed_keys(fixture)
    before = fixture.snapshot
    after = yield(fixture) && fixture.snapshot
    (before.keys | after.keys).reject { |key| before[key] == after[key] }
  end

  def with_fixture
    fixture = ScopeFixture.new
    yield fixture
  ensure
    fixture&.cleanup
  end
end
