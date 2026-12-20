# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "open3"
require_relative "../lib/giraffe"

# Real repository with a sibling `main` worktree and a run worktree on giraffe/test-run.
class ScopeRepos
  ENV_VARS = {"GIT_CONFIG_GLOBAL" => File::NULL, "GIT_CONFIG_SYSTEM" => File::NULL, "GIT_AUTHOR_NAME" => "t", "GIT_COMMITTER_NAME" => "t",
              "GIT_AUTHOR_EMAIL" => "t@example.invalid", "GIT_COMMITTER_EMAIL" => "t@example.invalid"}.freeze

  attr_reader :root, :main, :run

  def initialize(root)
    @root = root
    @main, @run = File.join(root, "main"), File.join(root, "run")
    seed
  end

  def commit(dir:, file:)
    File.write(File.join(dir, file), "#{file}\n")
    git(dir, "add", ".")
    git(dir, "commit", "-m", file)
  end

  def git(dir, *args)
    out, err, status = Open3.capture3(ENV_VARS, "git", *args, chdir: dir)
    raise "git #{args.join(" ")}: #{err}" unless status.success?
    out.empty? ? true : out
  end

  private

  def seed
    origin = File.join(root, "origin.git")
    git(root, "init", "--bare", "-b", "main", origin)
    git(root, "init", "-b", "main", main)
    2.times { |i| commit(dir: main, file: "a#{i}.txt") }
    publish(origin)
  end

  def publish(origin)
    git(main, "remote", "add", "origin", origin)
    git(main, "push", "-u", "origin", "main")
    git(main, "worktree", "add", "-b", "giraffe/test-run", run)
    commit(dir: run, file: "r0.txt")
  end
end

class WriterStateWorktreeScopeTest < Minitest::Test
  QUIET = {
    "commit on main" => ->(r) { r.commit(dir: r.main, file: "b.txt") },
    "create branch" => ->(r) { r.git(r.main, "branch", "fresh") },
    "move branch" => ->(r) { r.git(r.main, "branch", "-f", "other", "HEAD~1") },
    "delete branch" => ->(r) { r.git(r.main, "branch", "-D", "other") },
    "unrelated remote ref" => ->(r) { r.git(r.main, "update-ref", "refs/remotes/origin/other", "HEAD") },
    "fetch" => ->(r) { r.commit(dir: r.main, file: "c.txt") && r.git(r.main, "push", "origin", "main") && r.git(r.main, "fetch", "origin") }
  }.freeze

  LOUD = {
    "commit" => ->(r) { r.commit(dir: r.run, file: "r.txt") },
    "reset" => ->(r) { r.git(r.run, "reset", "--hard", "HEAD~1") },
    "update-ref" => ->(r) { r.git(r.run, "update-ref", "refs/heads/giraffe/test-run", r.git(r.main, "rev-parse", "HEAD").strip) },
    "tag" => ->(r) { r.git(r.run, "tag", "t1") },
    "push" => ->(r) { r.git(r.run, "push", "origin", "HEAD") },
    "switch" => ->(r) { r.git(r.run, "switch", "-c", "elsewhere") }
  }.freeze

  QUIET.each do |name, action|
    define_method("test_sibling_#{name.tr(" ", "_")}_keeps_snapshot") do
      before, after = states(action) { |repos| repos.git(repos.main, "branch", "other") }
      assert_equal before, after
    end
  end

  LOUD.each do |name, action|
    define_method("test_own_#{name.tr(" ", "_")}_changes_snapshot") do
      before, after = states(action)
      refute_equal before, after
    end
  end

  private

  def states(action)
    Dir.mktmpdir("ws-scope") do |dir|
      repos = ScopeRepos.new(File.realpath(dir))
      yield repos if block_given?
      [snapshot(repos), action.call(repos)].then { |before, _| [before, snapshot(repos)] }
    end
  end

  def snapshot(repos) = Giraffe::Git.new.writer_state(repos.run)
end
