# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "securerandom"
require "timeout"
require "tmpdir"
require "yaml"
require_relative "../../lib/giraffe/config"
require_relative "../../lib/giraffe/run"
require_relative "turnkey_e2e_scripts"
require_relative "turnkey_gh_stub"

# Unmocked subprocess, real git repo, and control RPC helpers for TurnkeyE2eTest.
module TurnkeyE2eFixture
  include TurnkeyE2eScripts
  BIN = File.expand_path("../../bin/giraffe", __dir__)

  def setup
    @tmp = File.realpath(Dir.mktmpdir("giraffe-turnkey-e2e-"))
    @bin_dir = File.join(tmp, "bin").tap { |dir| FileUtils.mkdir_p(dir) }
    write_repo_file(bin_dir, rel: "claude", content: "#!/bin/sh\nexit 0\n", executable: true)
    TurnkeyGhStub.install(bin_dir)
  end

  def teardown = FileUtils.remove_entry(tmp)

  private

  attr_reader :tmp, :bin_dir

  def init_repo_with_origin(name)
    bare = File.join(tmp, "#{name}-origin.git")
    repo = File.join(tmp, name)
    git_in(tmp, "init", "--bare", "-q", "-b", "main", bare)
    setup_local_repo(repo, bare: bare)
    [repo, bare]
  end

  def setup_local_repo(repo, bare:)
    FileUtils.mkdir_p(repo)
    git_in(repo, "init", "-q", "-b", "main")
    configure_git_identity(repo)
    git_in(repo, "remote", "add", "origin", bare)
  end

  def configure_git_identity(repo)
    git_in(repo, "config", "user.name", "Turnkey Test")
    git_in(repo, "config", "user.email", "turnkey@example.test")
    git_in(repo, "config", "commit.gpgsign", "false")
  end

  def commit_and_push(repo, message: "initial")
    git_in(repo, "add", ".")
    git_in(repo, "commit", "-q", "-m", message)
    git_in(repo, "push", "-q", "-u", "origin", "main")
    git_in(repo, "remote", "set-head", "origin", "main")
  end

  def write_repo_file(repo, rel:, content:, executable: false)
    full = File.join(repo, rel)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, content)
    File.chmod(0o755, full) if executable
    full
  end

  def write_repo_files(repo, files:)
    files.each { |rel, content| write_repo_file(repo, rel: rel, content: content) }
  end

  def base_env(extra = {})
    {"PATH" => "#{bin_dir}:#{ENV.fetch('PATH')}", "GIT_CONFIG_GLOBAL" => "/dev/null", "GIT_CONFIG_NOSYSTEM" => "1"}.merge(extra)
  end

  def giraffe_json(*args, stdin: "", env: {})
    out, err, status = Open3.capture3(base_env(env), RbConfig.ruby, BIN, *args, stdin_data: stdin)
    assert status.success?, "giraffe #{args.join(' ')} failed: #{err}\n#{out}"
    JSON.parse(out)
  end

  def control_call(config_path, payload:, env: {})
    args = config_path ? ["control", "--config", config_path] : ["control"]
    giraffe_json(*args, stdin: JSON.generate(payload), env: env)
  end

  def wait_for_run(config_path, run_id:, env: {}, &predicate)
    Timeout.timeout(25) { poll_run(config_path, run_id: run_id, env: env, &predicate) }
  end

  def poll_run(config_path, run_id:, env:)
    loop do
      row = control_call(config_path, payload: {"action" => "observe", "id" => run_id}, env: env).fetch("run")
      return row if yield(row)
      unexpected_stop?(row) ? raise("run stopped: #{row.slice('status', 'error', 'actions')}") : sleep(0.05)
    end
  end

  def unexpected_stop?(row)
    %w[failed cancelled].include?(row["status"]) || (row["status"] == "paused" && row["error"])
  end

  def start_via_control(config_path, ticket:, env: {})
    plan = control_call(config_path, payload: {"action" => "review", "ticket" => ticket}, env: env)
    started = control_call(config_path, payload: {"action" => "start", "ticket" => ticket,
                                                  "fingerprint" => plan["fingerprint"], "request_id" => plan["request_id"]}, env: env)
    started.fetch("run_id")
  end

  def node_artifacts(snapshot, family:)
    snapshot.fetch("nodes").flat_map { |n| n.fetch("artifacts", []) }.select { |a| a["family"] == family }
  end

  def non_darwin_sandbox_overrides
    RUBY_PLATFORM.include?("darwin") ? {} : {"sandbox_checks" => false, "build_sandbox" => "off"}
  end

  def git_in(dir, *args)
    out, err, status = Open3.capture3(base_env, "git", "-C", dir, *args)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?
    out.strip
  end
end
