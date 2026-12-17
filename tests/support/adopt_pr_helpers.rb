# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "shellwords"
require "tmpdir"
require_relative "../../lib/giraffe/cli_options"
require_relative "../../lib/giraffe/completion"
require_relative "../../lib/giraffe/control"

# Fixtures for Adopt PR control, workflow, and completion tests.
module AdoptPrHelpers
  def setup
    @dir = Dir.mktmpdir("giraffe-adopt-pr-")
    @repo, @root = init_repo(File.join(dir, "repo")), File.join(dir, "runs")
    @gh_state = File.join(dir, "gh-state").tap { |path| FileUtils.mkdir_p(path) }
    @config = build_config
  end

  def teardown = FileUtils.remove_entry(dir)

  private

  attr_reader :dir, :repo, :root, :gh_state, :config

  def init_repo(path)
    FileUtils.mkdir_p(path)
    git_in(path, "init", "-q", "-b", "main")
    commit_in(path, message: "base")
    path
  end

  def commit_in(path, message:)
    git_in(path, "-c", "user.name=Test", "-c", "user.email=test@example.org",
           "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-q", "-m", message)
  end

  def git_in(path, *args)
    out, err, status = Open3.capture3("git", "-C", path, *args)
    raise "git failed: #{err}" unless status.success?
    out.strip
  end

  def build_config
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => repo, "runs_dir" => root, "base" => "main", "pr_base" => "main",
      "github_repo" => "example/app", "runner" => "scripted",
      "checks" => [[RbConfig.ruby, "-e", "exit 0"]], "spec_command" => [RbConfig.ruby, "{spec}"]
    ))
  end

  def sample_pr(base:, head:, overrides: {})
    {"number" => 42, "state" => "OPEN", "url" => "https://github.com/example/app/pull/42", "title" => "Fix adopt PR flow",
     "body" => "Private PR body", "baseRefOid" => base, "headRefOid" => head, "baseRefName" => "main", "headRefName" => "feat/adopt",
     "isCrossRepository" => false, "headRepository" => {"name" => "app"}, "headRepositoryOwner" => {"login" => "example"},
     "comments" => [{"author" => {"login" => "alice"}, "body" => "Private comment", "createdAt" => "2026-12-10T00:00:00Z"}],
     "reviews" => [{"author" => {"login" => "bob"}, "state" => "COMMENTED", "body" => "Private review note", "submittedAt" => "2026-12-10T01:00:00Z"}]}.merge(overrides)
  end

  def sample_thread(body)
    [{"path" => "lib/app.rb", "line" => 12, "isResolved" => false, "isOutdated" => false,
      "comments" => {"totalCount" => 1, "nodes" => [{"author" => {"login" => "carol"}, "body" => body, "updatedAt" => "2026-12-10T02:00:00Z"}]}}]
  end

  def fake_gh_command(pr:, threads:)
    payload = [{"data" => {"repository" => {"pullRequest" => {"reviewThreads" => {"nodes" => threads}}}}}]
    Struct.new(:pr, :payload) do
      def run!(argv, **) = JSON.generate(argv[1] == "pr" ? pr : payload)
      def capture(_argv, **) = {"status" => 0, "stdout" => "", "stderr" => ""}
    end.new(pr, payload)
  end

  def with_env(extra)
    saved = extra.keys.to_h { |k| [k, ENV.fetch(k, nil)] }
    extra.each { |k, v| ENV[k] = v }
    yield
  ensure
    saved.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end
end
