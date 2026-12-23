# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../lib/giraffe/sandbox/claude_shell"
require_relative "../lib/giraffe/sandbox/git_worktree_paths"
require_relative "../lib/giraffe/sandbox/seatbelt"

# Creates a real temp git repo + linked worktree and cleans it up in teardown.
module LinkedWorktreeFixture
  GIT_ENV = {"GIT_CONFIG_GLOBAL" => File::NULL, "GIT_CONFIG_SYSTEM" => File::NULL, "GIT_AUTHOR_NAME" => "t",
             "GIT_COMMITTER_NAME" => "t", "GIT_AUTHOR_EMAIL" => "t@example.invalid", "GIT_COMMITTER_EMAIL" => "t@example.invalid"}.freeze

  private attr_reader :root, :main_repo, :worktree, :gitdir, :commondir, :seatbelt

  def setup_linked_repo(parent: Dir.tmpdir)
    @root = File.realpath(Dir.mktmpdir("giraffe-linked-wt-", parent))
    @main_repo, @worktree = File.join(root, "main"), File.join(root, "wt")
    build_linked_worktree(repo: main_repo, linked: worktree)
    @gitdir, @commondir = linked_metadata(main_repo)
    @seatbelt = Giraffe::Sandbox::Seatbelt.new
  end

  private def build_linked_worktree(repo:, linked:)
    FileUtils.mkdir_p(repo)
    seed_main_commit(repo)
    git(repo, "worktree", "add", "-b", "feat", linked)
  end

  private def seed_main_commit(repo)
    git(repo, "init", "-b", "main")
    File.write(File.join(repo, "a.txt"), "hello\n")
    File.write(File.join(repo, "parent-secret.txt"), "do-not-read\n")
    git(repo, "add", ".")
    git(repo, "commit", "-m", "init")
  end

  private def linked_metadata(repo)
    [File.realpath(File.join(repo, ".git", "worktrees", "wt")), File.realpath(File.join(repo, ".git"))]
  end

  private def git(dir, *args)
    out, err, status = Open3.capture3(GIT_ENV, "git", *args, chdir: dir)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?
    out
  end

  private def run_in_seatbelt(argv, cwd: worktree, network: true, writes: true)
    Open3.capture3(GIT_ENV, *seatbelt.wrap(argv, cwd: cwd, network: network, writes: writes), chdir: cwd)
  end

  private def resolve_paths(checkout, home: File.realpath(Dir.home))
    Giraffe::Sandbox::GitWorktreePaths.new(checkout, home: home, credentials: Giraffe::Sandbox::Seatbelt::CREDENTIALS).call
  end

  private def make_package(rel_path)
    File.write(File.join(worktree, "a.txt"), "modified\n")
    File.write(File.join(worktree, "secret.txt"), "do-not-read\n")
    File.join(worktree, rel_path).tap { |dir| FileUtils.mkdir_p(dir) }
  end

  private def seed_ignored_artifacts(pkg)
    write_and_commit_ignores
    FileUtils.mkdir_p(File.join(pkg, "dist"))
    File.write(File.join(pkg, "dist", "bundle.js"), "console.log(1)\n")
    File.write(File.join(pkg, "cache.tmp.log"), "tmp\n")
  end

  private def write_and_commit_ignores
    File.write(File.join(worktree, ".gitignore"), "dist/\n")
    File.write(File.join(worktree, "apps", ".gitignore"), "*.tmp.log\n")
    git(worktree, "add", ".gitignore", "apps/.gitignore")
    git(worktree, "commit", "-m", "add ignore rules")
  end

  private def write_fake_git_dir(dir, commondir_value: nil, backlink: nil)
    FileUtils.mkdir_p([File.join(dir, "objects"), File.join(dir, "refs")])
    File.write(File.join(dir, "HEAD"), "ref: refs/heads/main\n")
    File.write(File.join(dir, "commondir"), "#{commondir_value}\n") if commondir_value
    File.write(File.join(dir, "gitdir"), "#{backlink}\n") if backlink
  end
end

class GitWorktreePathsTest < Minitest::Test
  include LinkedWorktreeFixture

  BAD_GITFILES = ["", "not-a-gitdir\n", "gitdir: \n", "gitdir: a\0b\n", "gitdir: #{'x' * 5000}\n", "\xff\xfe".b].freeze

  def setup = setup_linked_repo
  def teardown
    FileUtils.remove_entry(root) if root && File.exist?(root)
  end

  def test_resolves_gitdir_and_commondir_for_real_linked_worktree
    assert_equal [gitdir, commondir], resolve_paths(worktree)
  end

  def test_resolves_relative_gitdir_in_gitfile
    rel = make_relative_worktree("rel-wt", rel_gitdir: "../main/.git/worktrees/rel")
    assert_equal [File.realpath(File.join(main_repo, ".git", "worktrees", "rel")), commondir], resolve_paths(rel)
  end

  def test_regular_repo_and_plain_dir_return_empty
    plain = File.join(root, "plain")
    FileUtils.mkdir_p(plain)
    assert_equal [], resolve_paths(main_repo)
    assert_equal [], resolve_paths(plain)
    assert_equal [], resolve_paths(File.join(root, "missing"))
  end

  def test_malformed_and_missing_gitfiles_return_empty
    bad = make_dir("bad")
    [*BAD_GITFILES, "gitdir: #{root}/nope\n"].each { |text| assert_bad_gitfile(bad, text: text) }
  end

  def test_symlinked_gitfile_returns_empty
    bad = make_dir("sym")
    File.symlink(File.join(worktree, ".git"), File.join(bad, ".git"))
    assert_equal [], resolve_paths(bad)
  end

  def test_credential_targets_are_refused
    fake_home = File.join(root, "fake-home")
    ssh = File.join(fake_home, ".ssh")
    write_fake_git_dir(ssh, commondir_value: "../..")
    assert_equal [], resolve_paths(worktree_pointing_to(ssh), home: fake_home)
  end

  def test_cyclic_commondir_terminates_safely
    cycle = File.join(root, "cycle")
    write_fake_git_dir(cycle, commondir_value: ".")
    assert_equal [], resolve_paths(worktree_pointing_to(cycle))
  end

  def test_unrelated_repo_without_backlink_is_refused
    assert_equal [], resolve_paths(worktree_pointing_to(commondir))
  end

  def test_forged_gitdir_with_external_commondir_is_refused
    forged = File.join(root, "forged")
    wt_dir = worktree_pointing_to(forged)
    write_fake_git_dir(forged, commondir_value: commondir, backlink: File.join(wt_dir, ".git"))
    assert_equal [], resolve_paths(wt_dir)
  end

  def test_mismatched_worktree_backlink_is_refused
    assert_equal [], resolve_paths(worktree_pointing_to(gitdir))
  end

  def test_claude_shell_grants_read_only_linked_git_metadata
    fs = claude_shell_fs(worktree)
    [gitdir, commondir].each do |dir|
      assert_includes fs.fetch("allowRead"), dir
      refute_includes fs.fetch("allowWrite"), dir
    end
  end

  private def claude_shell_fs(dir)
    config = {"build_sandbox" => "standard", "shell_domains" => []}
    Giraffe::Sandbox::ClaudeShell.new(config, env: {}, home: File.realpath(Dir.home)).profile(dir).sandbox.fetch("filesystem")
  end

  private def make_dir(name)
    File.join(root, name).tap { |dir| FileUtils.mkdir_p(dir) }
  end

  private def worktree_pointing_to(target)
    make_dir("bad-#{File.basename(target)}").tap { |dir| File.write(File.join(dir, ".git"), "gitdir: #{target}\n") }
  end

  private def make_relative_worktree(name, rel_gitdir:)
    rel = make_dir(name)
    write_fake_git_dir(File.join(main_repo, ".git", "worktrees", "rel"), commondir_value: "../..", backlink: File.join(rel, ".git"))
    File.write(File.join(rel, ".git"), "gitdir: #{rel_gitdir}\n")
    rel
  end

  private def assert_bad_gitfile(dir, text:)
    File.write(File.join(dir, ".git"), text)
    assert_equal [], resolve_paths(dir), "expected empty for #{text.byteslice(0, 30).inspect}"
  end
end

class SeatbeltLinkedWorktreeTest < Minitest::Test
  include LinkedWorktreeFixture

  def setup
    skip "Seatbelt requires macOS" unless RbConfig::CONFIG["host_os"].include?("darwin")
    setup_linked_repo(parent: Dir.home)
  end

  def teardown
    FileUtils.remove_entry(root) if root && File.exist?(root)
  end

  def test_git_commands_succeed_inside_linked_worktree_under_open_network_seatbelt
    File.write(File.join(worktree, "a.txt"), "modified\n")
    assert_git_ok("rev-parse", "--is-inside-work-tree", expected: "true\n")
    assert_git_ok("status", "--short", expected: " M a.txt\n")
    assert_git_ok("diff", expected: "-hello\n+modified\n")
    assert_git_ok("rev-parse", "--git-common-dir", expected: commondir)
  end

  def test_linked_worktree_allows_checkout_write_and_denies_parent_writes
    assert_write_allowed(File.join(worktree, "allowed-write.txt"))
    [gitdir, commondir, main_repo].each { |dir| assert_write_denied(dir, cwd: worktree, network: true) }
    assert_file_write_denied(File.join(worktree, ".git"))
  end

  def test_git_commands_succeed_from_monorepo_package_inside_linked_worktree
    pkg = make_package("apps/billing")
    seed_ignored_artifacts(pkg)
    assert_package_git_status_clean_of_ignored(pkg)
    assert_read_denied(File.join(worktree, "secret.txt"), cwd: pkg)
    assert_read_denied(File.join(main_repo, "parent-secret.txt"), cwd: pkg)
  end

  def test_symlinked_ancestor_gitignore_is_refused
    pkg = make_package("apps/billing")
    ignore = File.join(worktree, ".gitignore")
    File.symlink(File.join(main_repo, "parent-secret.txt"), ignore)
    assert_symlinked_ignore_excluded(pkg, ignore: ignore)
    assert_read_denied(ignore, cwd: pkg)
  end

  def test_linked_worktree_denies_reading_parent_repo_working_tree_with_network
    secret = File.join(main_repo, "parent-secret.txt")
    _out, err, status = run_in_seatbelt(["/bin/cat", secret], network: true)
    refute status.success?, "expected Seatbelt to deny reading parent repo file #{secret}"
    assert_includes err, "Operation not permitted"
  end

  def test_linked_worktree_denies_writes_to_git_metadata_even_under_tmpdir
    with_tmpdir_linked_repo do |tmp_main, tmp_wt|
      linked_metadata(tmp_main).each { |dir| assert_write_denied(dir, cwd: tmp_wt, network: false) }
    end
  end

  private def with_tmpdir_linked_repo
    tmp_root = File.realpath(Dir.mktmpdir("giraffe-tmp-wt-"))
    build_linked_worktree(repo: File.join(tmp_root, "main"), linked: File.join(tmp_root, "wt"))
    yield File.join(tmp_root, "main"), File.join(tmp_root, "wt")
  ensure
    FileUtils.remove_entry(tmp_root) if tmp_root && File.exist?(tmp_root)
  end

  private def assert_write_allowed(target)
    _out, err, status = run_in_seatbelt([RbConfig.ruby, "-e", "File.write(ARGV[0], 'ok')", target])
    assert status.success?, "expected write inside linked worktree to succeed: #{err}"
  end

  private def assert_write_denied(dir, cwd:, network:)
    target = File.join(dir, "forbidden-write.txt")
    _out, err, status = run_in_seatbelt([RbConfig.ruby, "-e", "File.write(ARGV[0], 'nope')", target], cwd: cwd, network: network)
    refute status.success?, "expected Seatbelt to deny write to #{target}"
    assert_includes err, "Operation not permitted"
    refute File.exist?(target)
  end

  private def assert_package_git_status_clean_of_ignored(pkg)
    assert_git_ok("rev-parse", "--is-inside-work-tree", cwd: pkg, expected: "true\n")
    out, err, status = run_in_seatbelt(%w[git status --short .], cwd: pkg, network: true, writes: true)
    assert status.success?, "git status failed: #{err}"
    assert_equal "", out
  end

  private def assert_symlinked_ignore_excluded(pkg, ignore:)
    meta = Giraffe::Sandbox::GitWorktreePaths.new(pkg, home: File.realpath(Dir.home), credentials: Giraffe::Sandbox::Seatbelt::CREDENTIALS).metadata
    refute_includes meta.read_literals, ignore
    refute_includes meta.read_literals, File.join(main_repo, "parent-secret.txt")
  end

  private def assert_read_denied(path, cwd:)
    _out, err, status = run_in_seatbelt(["/bin/cat", path], cwd: cwd, network: true)
    refute status.success?, "expected Seatbelt to deny reading #{path}"
    assert_includes err, "Operation not permitted"
  end

  private def assert_file_write_denied(target)
    _out, err, status = run_in_seatbelt([RbConfig.ruby, "-e", "File.write(ARGV[0], 'nope')", target])
    refute status.success?, "expected Seatbelt to deny overwriting #{target}"
    assert_includes err, "Operation not permitted"
  end

  private def assert_git_ok(*args, expected:, cwd: worktree)
    out, err, status = run_in_seatbelt(["git", *args], cwd: cwd, network: true, writes: true)
    assert status.success?, "git #{args.join(' ')} failed: #{err}"
    assert_includes out, expected
  end
end
