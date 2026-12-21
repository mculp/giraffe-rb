# frozen_string_literal: true

require "pathname"
require_relative "command"
require_relative "repository/remote_retry"
require_relative "repository/working_tree"

module Giraffe
  # Git operations shared by harnesses. Checkout creation and hook policy belong to the caller.
  class Repository
    # For output only the harness reads, which grows with the repository rather than with anything a person wrote.
    BOOKKEEPING_LIMIT = 256_000_000
    UNSET = Object.new.freeze
    private_constant :UNSET

    def initialize(command: Command.new, sleeper: Kernel.method(:sleep), **options)
      @command = RemoteRetry.new(command: command, sleeper: sleeper)
      @tree = WorkingTree.new(self)
      post_initialize(**options)
    end

    def call(repo, *args) = run_git(repo, *args, timeout: 120).strip

    def clean!(repo)
      raise Error, "worktree is dirty; inspect or restore interrupted work before resuming: #{repo}" unless call(repo, "status", "--porcelain=v1", "--untracked-files=all").empty?
    end

    # Checks the main checkout before a worktree exists, tolerating untracked .giraffe/ config and run files.
    def clean_checkout!(repo)
      status = call(repo, "status", "--porcelain=v1", "--untracked-files=all")
      return if status.lines.all? { |line| line.match?(%r{\A\?\? (?:"?)(?:.+/)?\.giraffe/}) }
      raise Error, "worktree is dirty; inspect or restore interrupted work before resuming: #{repo}"
    end

    def head(repo) = call(repo, "rev-parse", "HEAD")

    def resolve_commit(repo, *extra, ref: UNSET)
      call(repo, "rev-parse", "--verify", "#{pick(extra, value: ref, name: :ref)}^{commit}")
    end

    def fingerprint(repo) = identity(repo).merge(working_tree(repo))

    def unchanged!(repo, *extra, before: UNSET)
      expected = pick(extra, value: before, name: :before)
      raise Error, "read-only step changed the candidate or working tree" unless fingerprint(repo) == expected
    end

    # The block's value, once it is known not to have changed the candidate or working tree.
    def read_only(repo)
      before = fingerprint(repo)
      yield.tap { unchanged!(repo, before: before) }
    end

    def common(repo)
      File.realpath(File.expand_path(call(repo, "rev-parse", "--git-common-dir"), repo))
    end

    def commit(worktree, *extra, message: UNSET)
      note = pick(extra, value: message, name: :message)
      call(worktree, "add", "-A", "--", ".")
      return unless staged_change?(worktree)
      call(worktree, "-c", "core.hooksPath=/dev/null", "commit", "-m", note)
      head(worktree).tap { clean!(worktree) }
    end

    # Without hooks, like a commit: a pre-push hook would run the candidate's code with the credentials a push needs.
    def push(repo, *extra, branch: UNSET)
      call(repo, "-c", "core.hooksPath=/dev/null", "push", "origin", "HEAD:refs/heads/#{pick(extra, value: branch, name: :branch)}")
    end

    # For a prompt. Past the command limit a model is better off reading the files it needs.
    def diff(repo, *extra, base: UNSET)
      from = pick(extra, value: base, name: :base)
      run_git(repo, "diff", "--binary", "#{from}...HEAD", "--", timeout: 120, limit: Command::LIMIT)
    rescue CommandLimit
      "This diff is too large to include. Read the changed files:\n" + run_git(repo, "diff", "--stat", "#{from}...HEAD", "--", timeout: 120)
    end

    # Strict text diff for PR review: omits binary payloads and raises CommandLimit rather than falling back to stats.
    def text_diff(repo, *extra, base: UNSET, head: UNSET)
      from = base.equal?(UNSET) ? extra.fetch(0) { raise ArgumentError, "missing keyword: :base" } : base
      to = head.equal?(UNSET) ? extra.fetch(1, "HEAD") : head
      run_git(repo, "diff", "#{from}...#{to}", "--", timeout: 120, limit: Command::LIMIT)
    end

    # All or nothing: a patch that does not apply raises and leaves the tree alone.
    def apply(repo, *extra, patch: UNSET) = run_patch(repo, patch: pick(extra, value: patch, name: :patch))

    # The paths a patch touches, read from the patch itself rather than the tree it would change.
    def patch_paths(repo, *extra, patch: UNSET)
      raw = run_patch(repo, patch: pick(extra, value: patch, name: :patch), options: ["--numstat", "-z"])
      raw.split("\0").map { |entry| entry.split("\t", 3).last }
    end

    def ignored?(repo, *extra, path: UNSET) = exit_status(repo, "check-ignore", "-q", "--", pick(extra, value: path, name: :path)).zero?
    def tracked_paths(repo) = call(repo, "ls-files", "-z").split("\0")

    # What a path in the tree starts with when it is a hook, if hooks are configured: where a candidate could rewrite them.
    def hooks_prefix(repo)
      path = command.capture(["git", "config", "core.hooksPath"], cwd: repo)["stdout"].strip
      "#{Pathname.new(path).cleanpath}/" unless path.empty?
    end

    def changed_paths(repo) = tree.changed_paths(repo, raw: run_git(repo, "status", "--porcelain=v1", "-z", "--untracked-files=all"))

    def changed_file_states(repo) = tree.file_states(repo, paths: changed_paths(repo))

    private

    attr_reader :command, :tree

    def post_initialize(**); end

    def pick(extra, value:, name:)
      return value unless value.equal?(UNSET)
      return extra.first if extra.one?
      raise ArgumentError, "missing keyword: :#{name}"
    end

    # What a writer may not change, unlike its working tree.
    def identity(repo)
      {"head" => head(repo), "branch" => current_branch(repo), "common_git_dir" => common(repo),
       "origin" => remote_url(repo), "push_origin" => remote_url(repo, push: true)}
    end

    # A detached HEAD makes git exit 1 with nothing on stderr, and has no branch to name.
    def current_branch(repo) = command.capture(%w[git symbolic-ref --quiet --short HEAD], cwd: repo, timeout: 120, limit: BOOKKEEPING_LIMIT).then { |r| r["status"].zero? ? r["stdout"].strip : (r["status"] == 1 && r["stderr"].to_s.empty? ? nil : raise(Error, "could not read branch: git failed (#{r['status']}): #{Command.tail(r['stderr'].to_s)}")) }

    def remote_url(repo, push: false)
      args = push ? %w[remote get-url --push origin] : %w[remote get-url origin]
      result = command.capture(["git", *args], cwd: repo)
      result["status"].zero? ? result["stdout"].strip : nil
    end

    def working_tree(repo) = tree.snapshot(repo)

    # Exit status 1 says there is something staged, and 0 that there is not. Anything else is git failing to say.
    def staged_change?(repo)
      staged = exit_status(repo, "diff", "--cached", "--quiet")
      raise Error, "could not inspect staged change" unless [0, 1].include?(staged)
      staged == 1
    end

    # A hunk that ends on its changed line is taken to end the file unless told otherwise, and a model writes those.
    def run_patch(repo, patch:, options: [])
      result = command.capture(["git", "apply", "--unidiff-zero", *options, "-"], cwd: repo, input: patch)
      raise PatchRejected, "patch does not apply: #{apply_detail(result['stderr'])}" unless result["status"].zero?
      result["stdout"]
    end

    # Up to three non-empty stderr lines on one line, so the reason survives alongside the failing path.
    def apply_detail(stderr) = stderr.to_s.lines.map(&:strip).reject(&:empty?).first(3).join("; ").then { |text| text.length > 300 ? "#{text[0, 299]}…" : text }

    def run_git(repo, *args, limit: BOOKKEEPING_LIMIT, **options) = command.run!(["git", *args], cwd: repo, limit: limit, **options)
    def exit_status(repo, *args) = command.capture(["git", *args], cwd: repo)["status"]
  end
end
