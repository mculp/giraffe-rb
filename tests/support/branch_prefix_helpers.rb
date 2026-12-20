# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "securerandom"
require "tmpdir"
require_relative "../../lib/giraffe"
require_relative "../../lib/giraffe/control"
require_relative "../../lib/giraffe/steps/worktree"

# Fixtures for the branch_prefix tests: a real temporary git repo, configs built over it, and a recording step context.
module BranchPrefixHelpers
  RunDouble = Struct.new(:id, :config, :state)

  # Stands in for the engine's step context and records what the Worktree step stored.
  class RecordingContext
    attr_reader :run, :git, :worktree, :stored

    def initialize(run:, worktree:)
      @run, @git, @worktree, @stored = run, Giraffe::Git.new, worktree, {}
    end

    def checkpoint(*, **) = nil
    def finish = nil
    def put(name, content:) = stored.store(name, content)
  end

  def setup
    @dir = File.realpath(Dir.mktmpdir("giraffe-branch-prefix-"))
    @repo = File.join(dir, "repo")
    FileUtils.mkdir_p(repo)
    git("init", "-q", "-b", "main")
    git("-c", "user.name=Test", "-c", "user.email=test@example.test", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "base")
  end

  def teardown = FileUtils.remove_entry(dir)

  private

  attr_reader :dir, :repo

  def base_data
    {"repo" => repo, "base" => "main", "pr_base" => "main", "github_repo" => "example/app", "store" => "local",
     "runs_dir" => File.join(dir, "runs"), "checks" => [[RbConfig.ruby, "-e", "exit 0"]], "spec_command" => [RbConfig.ruby, "{spec}"]}
  end

  def build_config(overrides = {})
    data = Giraffe::Config::DEFAULTS.merge(base_data).merge(overrides)
    data.delete("branch_prefix") if overrides.empty?
    Giraffe::Config.new(data, resolved: false)
  end

  # Runs the real Worktree step in the temporary repo and returns the branch it created, with the run id masked.
  def worktree_branch(overrides, ticket:)
    run_id = "run-#{SecureRandom.hex(4)}"
    run = RunDouble.new(run_id, build_config(overrides), {"ticket" => ticket})
    context = RecordingContext.new(run: run, worktree: File.join(dir, "wt-#{run_id}"))
    Giraffe::Steps::Worktree.new.call(context)
    context.stored.fetch("worktree_manifest").fetch("branch").sub(run_id, "RUN")
  end

  def git(*args)
    out, err, status = Open3.capture3("git", "-C", repo, *args)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?
    out
  end
end
