# frozen_string_literal: true

require "fileutils"
require_relative "../branch_name"
require_relative "../command"
require_relative "../config/repo_location"
require_relative "../proof_root"

module Giraffe
  class Git
    # The checkouts a run works in: its own worktree, and a short-lived one for each proof.
    # Hook policy and failed-checkout cleanup stay in one place.
    class Checkouts
      # Resolves a worktree's base commit. Only when it is missing locally is the stacked parent branch fetched.
      class BaseResolver
        RESERVED_REF_PREFIXES = %w[+ refs/heads/ refs/tags/ refs/remotes/ refs/notes/ refs/replace/].freeze

        def self.for_run(git:, config:)
          resolver = new(git: git, command: Command.new)
          resolver.resolve(Config::RepoLocation.git_root(config), base: config["base"], fetch_ref: config["pr_base"])
        end

        def initialize(git:, command:)
          @git, @command = git, command
        end

        def resolve(repo, base:, fetch_ref: nil)
          git.resolve_commit(repo, ref: base)
        rescue Error
          raise unless (ref = fetchable_branch(repo: repo, ref: fetch_ref))
          git.call(repo, "fetch", "origin", "refs/heads/#{ref}")
          git.resolve_commit(repo, ref: base)
        end

        private

        attr_reader :git, :command

        def fetchable_branch(repo:, ref:)
          branch = ref.is_a?(String) ? ref.delete_prefix("refs/heads/") : nil
          branch if fetchable?(repo: repo, ref: branch)
        end

        def fetchable?(repo:, ref:)
          return false unless safe_branch?(ref)
          valid_ref?(repo: repo, ref: ref) && command.capture(%w[git remote get-url origin], cwd: repo)["status"].zero?
        end

        def safe_branch?(ref)
          ref && ref != "HEAD" && !ref.start_with?(*RESERVED_REF_PREFIXES) && BranchName.valid_name?(ref)
        end

        def valid_ref?(repo:, ref:)
          git.call(repo, "check-ref-format", "--branch", ref)
          true
        rescue Error
          false
        end
      end

      # A post-checkout hook may well install dependencies.
      TIMEOUT = 600
      NO_HOOKS = %w[-c core.hooksPath=/dev/null].freeze

      # The Git this belongs to answers questions about the repository. The command is the one that Git runs git with,
      # so a checkout stays inside the same limits, and is cancelled with the run.
      def initialize(git:, command:, checkout_hooks: nil, on_proof_checkout: nil)
        @git, @command, @checkout_hooks, @on_proof_checkout = git, command, checkout_hooks, on_proof_checkout
        @registry, @proof_root = Mutex.new, ProofRoot.new
      end

      def worktree(repo:, path:, branch:, **options)
        git.call(repo, "check-ref-format", "--branch", branch)
        base_sha = BaseResolver.new(git: git, command: command).resolve(repo, base: options.fetch(:base), fetch_ref: options[:fetch_ref])
        discard_unfinished(repo: repo, path: path, branch: branch) if File.exist?(path)
        create(repo: repo, path: path, branch: branch, base_sha: base_sha)
        {"path" => File.realpath(path), "branch" => branch, "base_sha" => base_sha, "common_git_dir" => git.common(repo)}
      end

      # Proofs may run at once, so each checkout is named after its own directory: git files a worktree under its last
      # path component, and two of one name would race for the same place.
      def at_commit(repo, sha:, &block)
        proof_root.directory do |directory|
          checked_out(repo: repo, target: File.join(directory, File.basename(directory)), sha: sha, &block)
        end
      end

      private

      # Held only while git adds or removes a worktree, and never while anything runs in one. That includes the
      # post-checkout hook, which git runs as part of adding.
      attr_reader :registry
      attr_reader :git, :command, :checkout_hooks, :on_proof_checkout, :proof_root

      # Never adopt an unrelated pre-existing branch implicitly.
      def create(repo:, path:, branch:, base_sha:)
        raise Error, "branch already exists outside this run: #{branch}" if branch?(repo: repo, branch: branch)
        FileUtils.mkdir_p(File.dirname(path))
        add(repo, target: path, sha: base_sha, options: ["-b", branch])
      end

      # Whatever the block or the checkout's hook did, nothing stays registered with the repository, even when the run
      # was cancelled or this proof was stopped because another failed.
      def checked_out(repo:, target:, sha:)
        add(repo, target: target, sha: sha, options: ["--detach"])
        on_proof_checkout&.call(target, git: git)
        yield target
      ensure
        Command.cleanup { remove(repo: repo, path: target) } if File.exist?(target)
      end

      # A worktree found here never finished being made, so nothing has worked in this one.
      def discard_unfinished(repo:, path:, branch:)
        raise Error, "unexpected existing worktree path: #{path}" unless File.directory?(path) && File.realpath(git.call(path, "rev-parse", "--show-toplevel")) == File.realpath(path)
        raise Error, "worktree belongs to another branch" unless git.call(path, "branch", "--show-current") == branch
        raise Error, "worktree belongs to another repository" unless git.common(path) == git.common(repo)
        remove(repo: repo, path: path)
        git.call(repo, *hook_flags, "branch", "-D", branch)
      end

      def branch?(repo:, branch:) = command.capture(["git", "show-ref", "--verify", "--quiet", "refs/heads/#{branch}"], cwd: repo)["status"].zero?

      # Checking out runs the project's post-checkout hook outside the checks' sandbox unless checkout_hooks is refuse.
      def add(repo, target:, sha:, options:)
        settings = {limit: Repository::BOOKKEEPING_LIMIT, timeout: TIMEOUT, env: ENV.slice(*Command::PROJECT_ENV), clean_env: true}
        registry.synchronize { command.run!(["git", *hook_flags, "worktree", "add", *options, target, sha], cwd: repo, **settings) }
        refuse_post_checkout_hook!(target) if refuse_hooks?
      end

      # Writable first: a spec or hook can leave a directory read-only, which nothing could then empty. Twice forced,
      # because git leaves a worktree it died making locked.
      def remove(repo:, path:)
        FileUtils.chmod_R("u+w", path, force: true)
        registry.synchronize { git.call(repo, *hook_flags, "worktree", "remove", "--force", "--force", path) }
      end

      def refuse_post_checkout_hook!(tree)
        hook = File.expand_path(git.call(tree, "rev-parse", "--git-path", "hooks/post-checkout"), tree)
        raise Error, "Checkout paused: this project does not allow executable post-checkout hooks." if File.file?(hook) && File.executable?(hook)
      end

      def refuse_hooks? = checkout_hooks == "refuse"
      def hook_flags = refuse_hooks? ? NO_HOOKS : []
    end
  end
end
