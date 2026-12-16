# frozen_string_literal: true

require "fileutils"
require "json"
require "json_schemer"
require "open3"
require "rbconfig"
require "securerandom"
require "stringio"
require "tmpdir"
require_relative "../../lib/giraffe/control"
require_relative "../../lib/giraffe/observer"
require_relative "../../lib/giraffe/project/driver"
require_relative "../../lib/giraffe/shapes"
require_relative "../../lib/giraffe/workflows/approval"
require_relative "../../lib/giraffe/workflows/gate"

# Writes real BUILD and PUBLISH artifacts + events onto an issue run so PR merge detection can inspect them.
class ProjectPublishManifestWriter
  def initialize(subject, sha:, pr:)
    @subject, @sha, @pr = subject, sha, pr
    @artifact_path = subject.path.sub(/\.jsonl\z/, ".artifacts.jsonl")
  end

  def write
    record_build
    record_publish
  end

  private

  attr_reader :subject, :sha, :pr, :artifact_path

  def record_build
    att = SecureRandom.uuid
    emit({"e" => "node", "node" => "BUILD", "phase" => "start", "attempt_id" => att, "iteration" => 1})
    store(meta(family: "build_manifest", node: "BUILD", attempt_id: att, perspective: "author"), content: {"candidate_sha" => sha})
    emit({"e" => "node", "node" => "BUILD", "phase" => "done", "attempt_id" => att, "iteration" => 1})
  end

  def record_publish
    att = SecureRandom.uuid
    emit({"e" => "node", "node" => "PUBLISH", "phase" => "start", "attempt_id" => att, "iteration" => 1})
    store(meta(family: "publish_manifest", node: "PUBLISH", attempt_id: att, perspective: "external_service"), content: manifest)
    emit({"e" => "publish", "pr" => pr, "candidate_sha" => sha})
    emit({"e" => "node", "node" => "PUBLISH", "phase" => "done", "attempt_id" => att, "iteration" => 1})
  end

  def emit(payload) = subject.store.event_log.emit(subject.path, run_id: subject.id, session: subject.state["session"], payload: payload)

  def store(metadata, content:)
    subject.store.artifact_log.store(artifact_path, execution_path: subject.path, run_id: subject.id, session: subject.state["session"],
                                     metadata: metadata, content: JSON.generate(content))
  end

  def meta(family:, node:, attempt_id:, perspective:)
    {"family" => family, "node" => node, "attempt_id" => attempt_id, "producer" => "giraffe-harness", "input_sha" => sha,
     "candidate_sha" => sha, "content_type" => "application/json", "wake_id" => nil, "perspective" => perspective, "covered_outcomes" => []}
  end

  def manifest
    {"schema_version" => 1, "action" => "created", "observed_at" => "2026-12-15T15:00:00Z", "repository" => {"id" => "R_1", "name_with_owner" => "example/app"},
     "pull_request" => {"id" => "PR_1", "number" => pr, "url" => "https://github.com/example/app/pull/#{pr}", "head_sha" => sha,
                        "head_ref" => "codex/iss-1", "base_ref" => "main", "is_draft" => true, "state" => "open", "updated_at" => "2026-12-15T15:00:00Z"}}
  end
end

module ProjectDriverFixtures
  def setup
    @dir = Dir.mktmpdir("giraffe-project-control-")
    @repo = File.join(dir, "app")
    init_git_repo
    @runs_dir = File.join(dir, "runs")
    @config, @spawned = build_config, []
  end

  def teardown = FileUtils.remove_entry(dir)

  private

  attr_reader :dir, :repo, :runs_dir, :config, :spawned

  def init_git_repo
    FileUtils.mkdir_p(repo)
    git("init", "-q", "-b", "main")
    git("-c", "user.name=Test", "-c", "user.email=test@example.test", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "base")
  end

  def build_config
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => repo, "runs_dir" => runs_dir, "base" => "main", "github_repo" => "example/app",
      "runner" => "scripted", "checks" => [[RbConfig.ruby, "-e", "exit 0"]], "spec_command" => [RbConfig.ruby, "{spec}"],
      "max_active_milestones" => 2, "max_active_issues" => 2))
  end

  def git(*args)
    out, err, status = Open3.capture3("git", "-C", repo, *args)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?
    out
  end

  def spawner = ->(child, _rev, initial:) { spawned << child.id if initial }
  def load_child(id) = Giraffe::Run.load(File.join(runs_dir, id, "run.jsonl"))

  def sample_project(blockers: [{"blocker" => "ISS-1", "blocked" => "ISS-3"}])
    {"project" => {"id" => "proj-1", "name" => "Platform Rollout", "url" => "https://linear.app/acme/project/platform-rollout"},
     "milestones" => [{"id" => "MS-1", "name" => "Foundation", "issue_ids" => %w[ISS-1 ISS-2]}, {"id" => "MS-2", "name" => "Launch", "issue_ids" => %w[ISS-3 ISS-4]}],
     "issues" => sample_issues, "blockers" => blockers}
  end

  def sample_issues
    [{"id" => "ISS-1", "title" => "Build graph core", "description" => "Must preserve export format v2", "milestone_id" => "MS-1"},
     {"id" => "ISS-2", "title" => "Add approval badge", "description" => "Show badge on narrow panels", "milestone_id" => "MS-1"},
     {"id" => "ISS-3", "title" => "Wire cross-milestone deploy", "description" => "Wait for merge", "milestone_id" => "MS-2"},
     {"id" => "ISS-4", "title" => "Ship telemetry", "description" => "Independent metric emitter", "milestone_id" => "MS-2"}]
  end

  def start_project(project_data = sample_project, cfg: config)
    review = Giraffe::Control::ProjectReview.new(cfg, input: {"action" => "review", "project" => project_data}, launcher: spawner).call
    started = Giraffe::Control::ProjectReview.new(cfg, input: start_input(project_data, review: review), launcher: spawner).call
    [review, started]
  end

  def start_input(project_data, review:)
    {"action" => "start", "project" => project_data, "request_id" => review["request_id"], "fingerprint" => review["fingerprint"]}
  end

  def load_project_trio(project_id)
    project = load_child(project_id)
    ms1 = load_child(project.state["children"]["MS-1"]["child_run_id"])
    [project, ms1, load_child(ms1.state["children"]["ISS-1"]["child_run_id"]), load_child(ms1.state["children"]["ISS-2"]["child_run_id"])]
  end
end
