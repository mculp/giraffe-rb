# frozen_string_literal: true

require "minitest/autorun"
require "digest"
require "fileutils"
require "open3"
require "tmpdir"
require_relative "../lib/giraffe/git"

# Pins what Giraffe::Git does through its public methods, in real temporary repositories, so the code behind them can
# be reshaped without anyone noticing. Expected values come from plain git or from the filesystem, never from Git.
require_relative "support/core_git_repository"

class GitTest < Minitest::Test
  include CoreGitRepository

  def test_worktree_is_a_new_branch_at_the_commit_the_base_names_and_the_manifest_says_so
    first = commit_after_tagged_base
    path = File.join(tmp, "runs/deeper/tree")
    manifest = worktree(path: path, base: "v1")
    assert_worktree_manifest(manifest: manifest, path: path, first: first)
    assert_checkout_matches_tag(first: first, path: path)
  end

  private def commit_after_tagged_base
    first = head
    sh(repo, "tag", "-a", "v1", "-m", "release", first)
    write("app.rb", content: "puts 'second'\n")
    commit_all("second")
    first
  end

  private def assert_worktree_manifest(manifest:, path:, first:)
    assert_equal %w[path branch base_sha common_git_dir], manifest.keys
    assert_equal({"path" => path, "branch" => "run-a", "base_sha" => first, "common_git_dir" => File.realpath(File.join(repo, ".git"))}, manifest)
  end

  private def assert_checkout_matches_tag(first:, path:)
    assert_equal first, head(path), "a tag names a commit, which the worktree starts from"
    assert_equal "run-a", branch(path)
    assert_equal "puts 'base'\n", File.read(File.join(path, "app.rb"))
    assert_includes registered_worktrees, path
  end

  def test_manifest_describes_the_worktree_by_its_resolved_path
    real = File.join(tmp, "real")
    Dir.mkdir(real)
    File.symlink(real, File.join(tmp, "link"))
    assert_equal File.join(real, "tree"), worktree(path: File.join(tmp, "link", "tree"))["path"]
  end

  def test_common_git_dir_is_the_same_from_the_repository_and_from_its_worktrees
    path = worktree["path"]
    assert_equal File.realpath(File.join(repo, ".git")), git.common(repo)
    assert_equal git.common(repo), git.common(path)
  end

  def test_a_branch_name_git_refuses_is_the_first_thing_refused
    # Both the base and the path would be refused too, if the branch name were not looked at first.
    File.write(File.join(tmp, "tree"), "in the way")
    error = assert_raises(Giraffe::Error) { worktree(branch: "bad..name", base: "no-such-ref") }
    assert_match(/\Agit failed \(\d+\): .*'bad\.\.name' is not a valid branch name/, error.message)
  end

  def test_a_base_that_is_not_a_commit_is_refused_and_nothing_is_made
    ["no-such-ref", "main^{tree}"].each do |base|
      assert_raises(Giraffe::Error) { worktree(base: base) }
    end
    refute File.exist?(File.join(tmp, "tree"))
    assert_empty sh(repo, "branch", "--list", "run-a")
  end

  def test_a_branch_that_already_exists_is_never_adopted
    taken = reserve_branch
    error = assert_raises(Giraffe::Error) { worktree(branch: "taken") }
    assert_equal "branch already exists outside this run: taken", error.message
    refute File.exist?(File.join(tmp, "tree"))
    assert_equal taken, head_of("taken")
  end

  private def reserve_branch
    taken = head
    sh(repo, "branch", "taken", taken)
    taken
  end
end

class GitWorktreeRecoveryTest < Minitest::Test
  include CoreGitRepository

  def test_an_unfinished_worktree_of_the_same_branch_is_made_again_from_the_base
    path = leave_locked_checkout
    manifest = worktree
    assert_rebuilt_checkout(path: path, manifest: manifest)
  end

  private def leave_locked_checkout
    path = committed_worktree
    write("stray.txt", content: "left by a hook that died", directory: path)
    sh(repo, "worktree", "lock", path)
    path
  end

  private def committed_worktree
    path = worktree["path"]
    write("app.rb", content: "puts 'work done in the dead worktree'\n", directory: path)
    commit_all("work", directory: path)
    path
  end

  private def assert_rebuilt_checkout(path:, manifest:)
    assert_equal path, manifest["path"]
    refute File.exist?(File.join(path, "stray.txt")), "it is made again, so nothing of the old one stays"
    assert_equal manifest["base_sha"], head_of("run-a"), "the branch starts over from the base"
    assert_equal [repo, path].sort, registered_worktrees.sort
  end

  def test_a_hook_failing_while_the_worktree_is_made_is_reported_and_the_worktree_made_again
    install_one_shot_failing_hook
    assert_match(/could not fetch gems/, assert_raises(Giraffe::Error) { worktree }.message)
    assert File.directory?(File.join(tmp, "tree")), "git leaves the worktree it died making"
    assert_rebuilt_after_hook_failure
  end

  private def install_one_shot_failing_hook
    once = File.join(tmp, "failed-once")
    install_hook("if [ ! -e #{once} ]; then touch #{once} stray.txt; echo 'could not fetch gems' >&2; exit 1; fi")
  end

  private def assert_rebuilt_after_hook_failure
    manifest = worktree
    refute File.exist?(File.join(manifest["path"], "stray.txt"))
    assert_equal manifest["base_sha"], head(manifest["path"])
  end

  def test_a_path_that_is_not_this_runs_unfinished_worktree_is_left_alone
    paths = prepare_non_worktree_paths
    assert_refused_and_preserved_non_worktrees(paths)
    other_branch, theirs = create_unrelated_checkouts
    assert_unrelated_checkouts_refused(other_branch: other_branch, theirs: theirs)
    assert_unrelated_checkouts_preserved(other_branch: other_branch, theirs: theirs)
  end

  private def prepare_non_worktree_paths
    file, plain, inside = [File.join(tmp, "a-file"), File.join(tmp, "plain"), File.join(repo, "inside")]
    File.write(file, "mine")
    [plain, inside].each { |directory| write("keep", content: "mine", directory: directory) }
    [file, plain, inside]
  end

  private def assert_refused_and_preserved_non_worktrees(paths)
    file, plain, inside = paths
    assert_non_worktree_paths_refused(file: file, plain: plain, inside: inside)
    [file, File.join(plain, "keep"), File.join(inside, "keep")].each { |kept| assert_equal "mine", File.read(kept) }
  end

  private def assert_unrelated_checkouts_preserved(other_branch:, theirs:)
    assert_includes registered_worktrees, other_branch
    assert_equal "other", branch(other_branch)
    assert_includes sh(File.join(tmp, "clone"), "worktree", "list", "--porcelain"), theirs
  end

  private def create_unrelated_checkouts
    other_branch, theirs = %w[other-branch theirs].map { |name| File.join(tmp, name) }
    sh(repo, "worktree", "add", "-q", "-b", "other", other_branch, "main")
    sh(tmp, "clone", "-q", repo, File.join(tmp, "clone"))
    sh(File.join(tmp, "clone"), "worktree", "add", "-q", "-b", "run-a", theirs, "main")
    [other_branch, theirs]
  end

  private def assert_non_worktree_paths_refused(file:, plain:, inside:)
    assert_equal "unexpected existing worktree path: #{file}", assert_raises(Giraffe::Error) { worktree(path: file) }.message
    assert_raises(Giraffe::Error) { worktree(path: plain) }
    assert_equal "unexpected existing worktree path: #{inside}", assert_raises(Giraffe::Error) { worktree(path: inside) }.message
  end

  private def assert_unrelated_checkouts_refused(other_branch:, theirs:)
    assert_equal "worktree belongs to another branch", assert_raises(Giraffe::Error) { worktree(path: other_branch) }.message
    assert_equal "worktree belongs to another repository", assert_raises(Giraffe::Error) { worktree(path: theirs) }.message
  end

  ## Hooks and the environment checkouts run them in
end

class GitCheckoutEnvironmentTest < Minitest::Test
  include CoreGitRepository

  def test_checkouts_give_a_hook_time_and_none_of_the_harness_credentials
    seen = install_environment_logging_hook
    command = run_both_checkout_kinds
    assert_equal 2, command.checkouts.size
    assert_checkout_options(command: command)
    assert_hook_environment(seen: seen)
  end

  private def install_environment_logging_hook
    seen = File.join(tmp, "hook-env.txt")
    install_hook("env >> #{seen}")
    %w[ANTHROPIC_API_KEY GH_TOKEN LINEAR_API_KEY].each { |name| ENV[name] = "controller-credential" }
    seen
  end

  private def run_both_checkout_kinds
    command = RecordingCommand.new
    git = Giraffe::Git.new(command: command)
    worktree(git: git)
    git.at_commit(repo, sha: head) { |_tree| nil }
    command
  end

  private def assert_checkout_options(command:)
    command.checkouts.each do |_argv, options|
      assert_sanitized_checkout(options)
    end
  end

  private def assert_sanitized_checkout(options)
    assert_equal 600, options[:timeout]
    assert options[:clean_env]
    assert_equal ENV.slice(*Giraffe::Command::PROJECT_ENV), options[:env]
    assert_equal Giraffe::Git::BOOKKEEPING_LIMIT, options[:limit]
  end

  private def assert_hook_environment(seen:)
    env = File.read(seen)
    assert_includes env, "PATH="
    %w[ANTHROPIC_API_KEY GH_TOKEN LINEAR_API_KEY].each { |name| refute_includes env, name }
  end

  def test_removing_a_worktree_is_forced_twice_because_a_dead_checkout_stays_locked
    command = RecordingCommand.new
    git = Giraffe::Git.new(command: command)
    path = recreate_locked_worktree(git)
    assert_equal [["git", "worktree", "remove", "--force", "--force", path]], command.removals.map(&:first)
  end

  private def recreate_locked_worktree(git)
    path = worktree(git: git)["path"]
    sh(repo, "worktree", "lock", path)
    worktree(git: git)
    path
  end

  ## Proof checkouts
end

class GitProofCheckoutTest < Minitest::Test
  include CoreGitRepository

  def test_at_commit_checks_out_that_commit_alone_and_takes_it_away_afterwards
    first = prepare_historical_checkout
    assert_checkout_and_block_result(first)
    assert_empty Dir.children(scratch)
    assert_equal [repo], registered_worktrees
  end

  private def assert_checkout_and_block_result(sha)
    observed = []
    result = git.at_commit(repo, sha: sha) { |tree| remember_checkout(tree, observed: observed) }
    assert_equal :the_blocks_value, result
    assert_historical_checkout(first: sha, seen: observed.first)
  end

  private def remember_checkout(tree, observed:)
    observed << visible_checkout(tree)
    :the_blocks_value
  end

  private def visible_checkout(tree)
    seen = {tree: tree, source: File.read(File.join(tree, "app.rb")), head: head(tree), branch: branch(tree), entries: Dir.children(File.dirname(tree))}
    File.write(File.join(File.dirname(tree), "shots"), "kept beside the tree, removed with it")
    seen
  end

  private def prepare_historical_checkout
    first = head
    write("app.rb", content: "puts 'second'\n")
    commit_all("second")
    write("app.rb", content: "puts 'not committed'\n")
    first
  end

  private def assert_historical_checkout(first:, seen:)
    assert_equal({source: "puts 'base'\n", head: first, branch: "", entries: ["tree"]}, seen.slice(:source, :head, :branch, :entries))
    assert_equal "tree", File.basename(seen[:tree])
    assert_equal scratch, File.dirname(File.dirname(seen[:tree]))
    assert File.basename(File.dirname(seen[:tree])).start_with?("giraffe-proof-")
  end

  def test_at_commit_takes_the_checkout_away_when_the_block_raises
    boom = Class.new(StandardError)
    tree = assert_proof_block_raises(boom)
    refute File.exist?(tree)
    assert_empty Dir.children(scratch)
    assert_equal [repo], registered_worktrees
  end

  private def assert_proof_block_raises(boom)
    observed = []
    assert_raises(boom) { raise_inside_checkout(boom, observed: observed) }
    observed.fetch(0)
  end

  private def raise_inside_checkout(boom, observed:)
    git.at_commit(repo, sha: head) do |tree|
      observed << tree
      raise boom
    end
  end
end

class GitProofCleanupTest < Minitest::Test
  include CoreGitRepository

  def test_each_at_commit_gets_a_checkout_of_its_own
    trees = []
    2.times { git.at_commit(repo, sha: head) { |tree| trees << tree } }
    git.at_commit(repo, sha: head) { |outer| assert_nested_checkout(outer, trees: trees) }
    assert_unique_clean_checkouts(trees: trees)
  end

  private def assert_nested_checkout(outer, trees:)
    git.at_commit(repo, sha: head) do |inner|
      trees.push(outer, inner)
      assert_equal [repo, outer, inner].sort, registered_worktrees.sort
    end
  end

  private def assert_unique_clean_checkouts(trees:)
    assert_equal trees.size, trees.uniq.size
    assert_empty Dir.children(scratch)
    assert_equal [repo], registered_worktrees
  end

  def test_at_commit_of_a_commit_git_cannot_find_reports_that_and_has_nothing_to_remove
    command = RecordingCommand.new
    error = assert_raises(Giraffe::Error) { Giraffe::Git.new(command: command).at_commit(repo, sha: "0" * 40) { |_tree| flunk "there is nothing to check out" } }
    assert_match(/invalid reference/, error.message)
    assert_empty command.removals, "a checkout that was never made is not removed, which would hide why it was not made"
    assert_empty Dir.children(scratch)
  end

  def test_proof_checkout_whose_hook_fails_reports_it_and_leaves_nothing_registered
    install_hook("echo 'bundle install failed' >&2; exit 1")
    ran = false
    assert_proof_hook_failure(ran: ran)
  end

  private def assert_proof_hook_failure(ran:)
    error = assert_raises(Giraffe::Error) { git.at_commit(repo, sha: head) { |_tree| ran = true } }
    assert_match(/bundle install failed/, error.message)
    refute ran
    assert_equal [repo], registered_worktrees
    assert_empty Dir.children(scratch)
  end

  def test_a_read_only_directory_left_in_a_checkout_does_not_stop_it_being_removed
    leftover = leave_read_only_proof_directory
    refute File.exist?(leftover)
    assert_equal [repo], registered_worktrees
  end

  private def leave_read_only_proof_directory
    git.at_commit(repo, sha: head) do |tree|
      write("cache/ro/x", content: "", directory: tree)
      File.chmod(0o500, File.join(tree, "cache/ro"))
      tree
    end
  end

  ## The fingerprint a read-only step is held to


end

class GitFingerprintTest < Minitest::Test
  include CoreGitRepository

  def expected_fingerprint(directory = repo)
    stripped = ->(*args) { sh(directory, *args).strip }
    {"head" => stripped.("rev-parse", "HEAD"), "branch" => stripped.("symbolic-ref", "--short", "HEAD"),
     "common_git_dir" => File.realpath(File.join(directory, ".git")), "origin" => stripped.("remote", "get-url", "origin"),
     "push_origin" => stripped.("remote", "get-url", "--push", "origin"), "status" => stripped.("status", "--porcelain=v1", "--untracked-files=all"),
     "diff" => Digest::SHA256.hexdigest(stripped.("diff", "--binary", "HEAD", "--")), "index" => Digest::SHA256.hexdigest(stripped.("ls-files", "--stage"))}
  end

  # The same bytes every time but one, and a NUL among them so that git takes it for binary.
  def binary(byte) = (0..255).to_a.pack("C*").tap { |bytes| bytes.setbyte(10, byte) }

  def make_the_tree_untidy
    commit_binary_and_configure_push
    leave_dirty_and_staged_files
  end

  private def commit_binary_and_configure_push
    write("blob.bin", content: binary(0))
    commit_all("a binary file")
    sh(repo, "remote", "set-url", "--push", "origin", File.join(tmp, "push-only.git"))
  end

  private def leave_dirty_and_staged_files
    write("app.rb", content: "puts 'edited'\n")
    write("blob.bin", content: binary(2))
    write("staged.rb", content: "puts 'staged'\n")
    sh(repo, "add", "staged.rb")
    write("untracked/deep/file.rb", content: "puts 'untracked'\n")
  end

  def test_fingerprint_is_the_commit_the_branch_the_remotes_and_the_state_of_the_tree
    assert_equal expected_fingerprint, git.fingerprint(repo)
    make_the_tree_untidy
    fingerprint = git.fingerprint(repo)
    assert_dirty_fingerprint(fingerprint: fingerprint)
  end

  private def assert_dirty_fingerprint(fingerprint:)
    assert_equal expected_fingerprint, fingerprint
    assert_equal %w[head branch common_git_dir origin push_origin status diff index], fingerprint.keys
    refute_equal fingerprint["origin"], fingerprint["push_origin"]
    refute_equal Digest::SHA256.hexdigest(""), fingerprint["diff"]
  end

  def test_fingerprint_names_the_short_branch_on_a_normal_branch
    assert_equal sh(repo, "symbolic-ref", "--short", "HEAD").strip, git.fingerprint(repo)["branch"]
  end

  def test_fingerprint_of_a_detached_head_has_a_nil_branch
    expected = expected_fingerprint.merge("branch" => nil).tap { sh(repo, "checkout", "-q", "--detach") }
    assert_equal expected, git.fingerprint(repo)
  end

  def test_a_detached_head_still_guards_the_working_tree_and_head
    sh(repo, "checkout", "-q", "--detach")
    assert_read_only_refuses { write("app.rb", content: "puts 'changed'\n") }
    sh(repo, "checkout", "-q", "--detach")
    assert_read_only_refuses { sh(repo, "commit", "-q", "--allow-empty", "-m", "moved") }
  end

  private def assert_read_only_refuses(&)
    error = assert_raises(Giraffe::Error) { git.read_only(repo, &) }
    assert_equal "read-only step changed the candidate or working tree", error.message
  end

  def test_fingerprint_of_a_corrupt_repository_still_raises_a_clear_error
    File.write(File.join(repo, ".git", "HEAD"), "garbage\n")
    assert_raises(Giraffe::Error) { git.fingerprint(repo) }
  end

  def test_fingerprint_of_something_that_is_not_a_repository_still_fails_clearly
    Dir.mktmpdir { |dir| assert_raises(Giraffe::Error) { git.fingerprint(dir) } }
  end

  def test_fingerprint_moves_with_every_part_of_what_a_read_only_step_must_not_change
    assert_touch_does_not_change_fingerprint
    second_edit = assert_distinct_binary_diffs
    assert_staged_branch_and_head_changes(second_edit: second_edit)
  end

  private def assert_touch_does_not_change_fingerprint
    write("blob.bin", content: binary(0))
    commit_all("a binary file")
    still = git.fingerprint(repo)
    FileUtils.touch(File.join(repo, "app.rb"))
    assert_equal still, git.fingerprint(repo), "touching a file changes nothing"
  end

  private def assert_distinct_binary_diffs
    first_edit, second_edit = [2, 3].map { |byte| fingerprint_with_edited_byte(byte) }
    refute_equal first_edit["diff"], second_edit["diff"], "two different edits of a binary file are two different diffs"
    assert_equal first_edit["status"], second_edit["status"]
    second_edit
  end

  private def fingerprint_with_edited_byte(byte)
    write("blob.bin", content: binary(byte))
    git.fingerprint(repo)
  end

  private def assert_staged_branch_and_head_changes(second_edit:)
    sh(repo, "add", "blob.bin")
    refute_equal second_edit["index"], git.fingerprint(repo)["index"]
    assert_branch_and_head_changes(second_edit)
  end

  private def assert_branch_and_head_changes(second_edit)
    sh(repo, "checkout", "-q", "-b", "elsewhere")
    assert_equal "elsewhere", git.fingerprint(repo)["branch"]
    commit_all("work on it")
    refute_equal second_edit["head"], git.fingerprint(repo)["head"]
  end

  def test_read_only_returns_what_its_block_returns_and_refuses_a_block_that_changed_the_tree
    assert_equal :unchanged, git.read_only(repo) { :unchanged }
    error = assert_raises(Giraffe::Error) { git.read_only(repo) { write("app.rb", content: "puts 'changed'\n") } }
    assert_equal "read-only step changed the candidate or working tree", error.message
    assert_equal "puts 'changed'\n", File.read(File.join(repo, "app.rb")), "it reports the change and leaves the tree as it found it"
  end

  ## Committing
end

class GitCommitTest < Minitest::Test
  include CoreGitRepository

  def test_commit_makes_one_commit_of_everything_and_returns_it
    before = prepare_every_kind_of_commit_change
    sha = git.commit(repo, message: "A title\n\nA body")
    assert_committed_changes(sha: sha, before: before)
  end

  private def prepare_every_kind_of_commit_change
    before = commit_ignore_rule
    write("app.rb", content: "puts 'edited'\n")
    write("new/dir/added.rb", content: "puts 'added'\n")
    write("ignored.log", content: "not for the commit")
    before
  end

  private def commit_ignore_rule
    write(".gitignore", content: "ignored.log\n")
    commit_all("ignore logs")
  end

  private def assert_committed_changes(sha:, before:)
    assert_equal head, sha
    assert_equal before, sh(repo, "rev-parse", "HEAD~1").strip
    assert_equal "A title\n\nA body", sh(repo, "log", "-1", "--format=%B").strip
    assert_equal %W[M\tapp.rb A\tnew/dir/added.rb], sh(repo, "show", "--name-status", "--format=", "HEAD").lines.map(&:chomp)
    assert_empty sh(repo, "status", "--porcelain=v1")
  end

  def test_commit_with_nothing_to_commit_returns_nil_and_adds_no_commit
    before = create_only_an_ignored_change
    assert_nil git.commit(repo, message: "nothing")
    assert_equal before, head
  end

  private def create_only_an_ignored_change
    write(".gitignore", content: "ignored.log\n")
    commit_all("ignore logs")
    before = head
    write("ignored.log", content: "not a change")
    before
  end

  def test_commit_deletes_what_was_deleted
    File.delete(File.join(repo, "app.rb"))
    sha = git.commit(repo, message: "remove app")
    assert_equal head, sha
    assert_equal "", sh(repo, "ls-files").strip
  end

  def test_commit_runs_no_hooks
    marker = install_failing_commit_hooks
    sha = git.commit(repo, message: "no hooks")
    assert_equal head, sha
    refute File.exist?(marker)
  end

  private def install_failing_commit_hooks
    marker = File.join(tmp, "hook-ran")
    %w[pre-commit commit-msg post-commit].each { |name| install_hook("touch #{marker}; exit 1", name: name) }
    write("app.rb", content: "puts 'edited'\n")
    marker
  end

  def test_commit_refuses_to_go_on_when_git_cannot_say_whether_anything_is_staged
    broken = {%w[git diff --cached --quiet] => -> { {"status" => 2, "stdout" => "", "stderr" => "cannot say"} }}
    before = head
    write("app.rb", content: "puts 'edited'\n")
    assert_staged_inspection_stops_commit(broken: broken, before: before)
  end

  private def assert_staged_inspection_stops_commit(broken:, before:)
    error = assert_raises(Giraffe::Error) { Giraffe::Git.new(command: RecordingCommand.new(broken)).commit(repo, message: "edit") }
    assert_equal "could not inspect staged change", error.message
    assert_equal before, head
  end

  def test_commit_checks_the_tree_is_clean_afterwards
    dirty = {%w[git status --porcelain=v1 --untracked-files=all] => -> { {"status" => 0, "stdout" => " M app.rb\n", "stderr" => ""} }}
    write("app.rb", content: "puts 'edited'\n")
    error = assert_raises(Giraffe::Error) { Giraffe::Git.new(command: RecordingCommand.new(dirty)).commit(repo, message: "edit") }
    assert_equal "worktree is dirty; inspect or restore interrupted work before resuming: #{repo}", error.message
  end

  ## What changed in the tree
end

class GitChangedPathsTest < Minitest::Test
  include CoreGitRepository

  def test_changed_paths_of_a_clean_tree_is_empty
    assert_empty git.changed_paths(repo)
  end

  def test_changed_paths_lists_every_path_status_reports_and_the_old_path_of_a_rename_or_copy
    body = seed_rename_and_copy_paths
    edit_delete_rename_and_copy
    stage_and_add_untracked_files(body: body)
    assert_rename_and_copy_paths(git.changed_paths(repo))
  end

  private def assert_rename_and_copy_paths(paths)
    assert_equal ["copy of source.txt", "edit.txt", "gone.txt", "line\nbreak.txt", "new name.txt", "old name.txt", "source.txt", "source.txt", "sub/dir/untracked.txt", "ünï.txt"], paths.sort
    assert_follows(paths, first: "new name.txt", second: "old name.txt")
    assert_follows(paths, first: "copy of source.txt", second: "source.txt")
  end

  private def seed_rename_and_copy_paths
    sh(repo, "config", "status.renames", "copies")
    body = (1..30).map { |number| "line #{number}\n" }.join
    write_copied_files(body)
    commit_all("files to change")
    body
  end

  private def write_copied_files(body)
    contents = {"keep.txt" => "keep\n", "edit.txt" => "edit\n", "gone.txt" => "gone\n", "old name.txt" => body,
                "source.txt" => "#{body}tail\n", ".gitignore" => "ignored.log\n"}
    contents.each { |name, text| write(name, content: text) }
  end

  private def edit_delete_rename_and_copy
    write("edit.txt", content: "edited\n")
    File.delete(File.join(repo, "gone.txt"))
    sh(repo, "mv", "old name.txt", "new name.txt")
    FileUtils.cp(File.join(repo, "source.txt"), File.join(repo, "copy of source.txt"))
  end

  private def stage_and_add_untracked_files(body:)
    write("source.txt", content: "#{body}tail\nmore\n")
    sh(repo, "add", "-A")
    ["sub/dir/untracked.txt", "ünï.txt", "line\nbreak.txt", "ignored.log"].each { |name| write(name, content: "untracked\n") }
  end

  def test_changed_file_states_describe_each_changed_path_by_what_is_on_disk
    seed_file_kinds
    replace_regular_files
    replace_symlinks
    add_nested_repository

    assert_equal expected_file_states, git.changed_file_states(repo)
  end

  private def expected_file_states
    files = {"plain.txt" => "plain, changed\n", "run.sh" => "run.sh\n", "dir" => "now a file\n"}
    files.to_h { |name, content| [name, ["file", mode(name), Digest::SHA256.hexdigest(content)]] }.merge(expected_links_and_removals)
  end

  private def expected_links_and_removals
    {"link" => ["link", mode("link"), "elsewhere"], "dangling" => ["link", mode("dangling"), "missing"],
     "nested/" => ["directory", mode("nested"), nil], "gone.txt" => nil, "dir/file.txt" => nil}
  end

  private def mode(name)
    File.lstat(File.join(repo, name)).mode
  end

  private def seed_file_kinds
    write("dir/file.txt", content: "inner\n")
    %w[plain.txt run.sh gone.txt].each { |name| write(name, content: "#{name}\n") }
    File.symlink("plain.txt", File.join(repo, "link"))
    commit_all("kinds of file")
  end

  private def replace_regular_files
    write("plain.txt", content: "plain, changed\n")
    File.chmod(0o755, File.join(repo, "run.sh"))
    File.delete(File.join(repo, "gone.txt"))
    FileUtils.rm_rf(File.join(repo, "dir"))
    File.write(File.join(repo, "dir"), "now a file\n")
  end

  private def replace_symlinks
    File.delete(File.join(repo, "link"))
    File.symlink("elsewhere", File.join(repo, "link"))
    File.symlink("missing", File.join(repo, "dangling"))
  end

  private def add_nested_repository
    nested = File.join(repo, "nested")
    write("inside.txt", content: "inside\n", directory: nested)
    sh(nested, "init", "-q")
  end
end

# Ensures git stderr diagnostics do not break branch lookups on attached HEADs.
class GitFingerprintDiagnosticsTest < Minitest::Test
  include CoreGitRepository

  def test_fingerprint_keeps_branch_when_git_writes_diagnostics_to_stderr
    expected = sh(repo, "symbolic-ref", "--short", "HEAD").strip
    assert_equal expected, Giraffe::Repository.new(command: tracing_command).fingerprint(repo)["branch"]
  end

  private def tracing_command
    real = Giraffe::Command.new
    Object.new.tap do |cmd|
      cmd.define_singleton_method(:run!) { |argv, **opts| real.run!(argv, **opts) }
      cmd.define_singleton_method(:capture) { |argv, **opts| real.capture(argv, **opts).then { |res| argv.include?("symbolic-ref") ? res.merge("stderr" => "trace\n") : res } }
    end
  end
end
