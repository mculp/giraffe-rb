# frozen_string_literal: true

require "fileutils"
require "open3"
require "rbconfig"
require "securerandom"
require "tmpdir"
require_relative "../../lib/giraffe/control"
require_relative "../../lib/giraffe/project/driver"

# Shared setup and launch helpers for ProjectPresetsTest.
module ProjectPresetsHelpers
  def setup
    @dir = Dir.mktmpdir("giraffe-project-presets-")
    @repo, @runs_dir, @spawned = init_repo(File.join(dir, "app")), File.join(dir, "runs"), []
    @base = default_base
  end

  def teardown = FileUtils.remove_entry(dir)

  private

  attr_reader :dir, :repo, :runs_dir, :spawned, :base, :sha

  def init_repo(path)
    FileUtils.mkdir_p(path)
    git_in(path, "init", "-q", "-b", "main")
    git_in(path, "-c", "user.name=Test", "-c", "user.email=test@example.test", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "base")
    path
  end

  # Config keys a test class adds to the default repo config.
  def extra_base = {}

  def default_base
    Giraffe::Config::DEFAULTS.merge(extra_base).merge(
      "store" => "local", "repo" => repo, "runs_dir" => runs_dir, "base" => "main", "pr_base" => "main",
      "github_repo" => "example/app", "runner" => "scripted",
      "checks" => [[RbConfig.ruby, "-e", "exit 0"]], "spec_command" => [RbConfig.ruby, "{spec}"]
    )
  end

  def git(*args) = git_in(repo, *args)

  def git_in(path, *args)
    out, err, status = Open3.capture3("git", "-C", path, *args)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?
    out
  end

  def config_for(preset)
    config = Giraffe::Config.new(base)
    config.pinned(Giraffe::Workflows::Library.new(config).resolve(preset))
  end

  def spawner
    lambda do |child, _revision, initial:|
      spawned << [child.state.dig("ticket", "id"), child.state["parent_run_id"], child.config["base"], child.config["pr_base"], child.id] if initial
    end
  end

  def sample_project
    {"project" => {"id" => "proj-1", "name" => "Checkout", "url" => "https://linear.app/acme/project/checkout"},
     "milestones" => [{"id" => "MS-1", "name" => "Core", "issue_ids" => %w[ISS-2 ISS-1]}],
     "issues" => sample_issues, "blockers" => [{"blocker" => "ISS-1", "blocked" => "ISS-2"}]}
  end

  def sample_issues
    [{"id" => "ISS-2", "title" => "Second step", "description" => "Wire the checkout button", "milestone_id" => "MS-1"},
     {"id" => "ISS-1", "title" => "First step", "description" => "Add cart state", "milestone_id" => "MS-1"},
     {"id" => "ISS-3", "title" => "Third step", "description" => "Show receipt", "milestone_id" => "MS-1"}]
  end

  def start_project(preset, data: sample_project)
    config = config_for(preset)
    [config, launch_project(config, data: data)]
  end

  def launch_project(config, data: sample_project, workflow_id: nil)
    request = {"project" => data}.merge("workflow_id" => workflow_id).compact
    review = Giraffe::Control::ProjectReview.new(config, input: request.merge("action" => "review"), launcher: spawner).call
    started = Giraffe::Control::ProjectReview.new(config, input: request.merge("action" => "start", "request_id" => review["request_id"], "fingerprint" => review["fingerprint"]), launcher: spawner).call
    @sha = git("rev-parse", "HEAD").strip
    child_run(started["run_id"])
  end

  def child_run(id) = Giraffe::Run.load(File.join(runs_dir, id, "run.jsonl"))

  def deliver_branch!(child, prefix: "giraffe/")
    git("checkout", "-q", "-b", "#{prefix}#{child.id}")
    git("-c", "user.name=Test", "-c", "user.email=test@example.test", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "work")
    head = git("rev-parse", "HEAD").strip
    git("checkout", "-q", "main")
    head.tap { child.update(status: "delivered") }
  end
end
