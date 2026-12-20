# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../../lib/giraffe/config"
require_relative "../../lib/giraffe/init"
require_relative "../../lib/giraffe/control"

# Temporary git repo and CLI helpers for Init and RepoDefaults tests.
module InitFixture
  BIN = File.expand_path("../../bin/giraffe", __dir__)

  def setup
    @tmp = File.realpath(Dir.mktmpdir("giraffe-init-"))
    @bin_dir = File.join(tmp, "bin").tap { |dir| FileUtils.mkdir_p(dir) }
  end

  def teardown = FileUtils.remove_entry(tmp)

  private

  attr_reader :tmp, :bin_dir

  def create_git_repo(name, branch: "main", remote: nil)
    path = File.join(tmp, name).tap { |dir| FileUtils.mkdir_p(dir) }
    init_git_commit(path, branch: branch)
    git_in(path, "remote", "add", "origin", remote) if remote
    path
  end

  def init_git_commit(path, branch:)
    git_in(path, "init", "-q", "-b", branch)
    git_in(path, "config", "user.name", "Test")
    git_in(path, "config", "user.email", "test@example.test")
    git_in(path, "config", "commit.gpgsign", "false")
    git_in(path, "commit", "-q", "--allow-empty", "-m", "init")
  end

  def attach_bare_origin(repo, branch: "main")
    bare = File.join(tmp, "#{File.basename(repo)}-origin.git")
    git_in(tmp, "init", "--bare", "-q", "-b", branch, bare)
    push_origin_head(repo, bare: bare, branch: branch)
    bare
  end

  def push_origin_head(repo, bare:, branch:)
    git_in(repo, "remote", "add", "origin", bare)
    git_in(repo, "push", "-q", "-u", "origin", branch)
    git_in(repo, "remote", "set-head", "origin", branch)
  end

  def write_file(base, rel:, content: "", executable: false)
    full = File.join(base, rel)
    FileUtils.mkdir_p(File.dirname(full))
    File.write(full, content)
    File.chmod(0o755, full) if executable
    full
  end

  def write_files(base, files:)
    files.each { |rel, content| write_file(base, rel: rel, content: content) }
  end

  def stub_bins(*names)
    dir = File.join(tmp, "stubs-#{names.join('-')}")
    FileUtils.mkdir_p(dir)
    names.each { |name| write_file(dir, rel: name, content: "#!/bin/sh\nexit 0\n", executable: true) }
    dir
  end

  def run_cli(*args, stdin: "", env: {})
    merged = {"PATH" => "#{stub_bins('claude', 'gh')}:#{ENV.fetch('PATH')}"}.merge(env)
    Open3.capture3(merged, RbConfig.ruby, BIN, *args, stdin_data: stdin)
  end

  def git_in(dir, *args)
    out, err, status = Open3.capture3("git", "-C", dir, *args)
    raise "git failed: #{err}" unless status.success?
    out.strip
  end
end
