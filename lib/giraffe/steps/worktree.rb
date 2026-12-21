# frozen_string_literal: true

require_relative "../worktree/hydrator"

module Giraffe
  module Steps
    # Makes the run's own worktree on a branch of its own, hydrates allowlisted gitignored dependency dirs,
    # runs configured setup_commands, and keeps the commit it was cut from.
    class Worktree
      def call(context)
        manifest = create_worktree(context)
        extras = hydrate_worktree(context)
        context.checkpoint("base_sha", value: manifest["base_sha"])
        context.put("worktree_manifest", content: manifest_content(context, manifest: manifest, extras: extras))
        context.finish
      end

      private

      def manifest_content(context, manifest:, extras:)
        subdir = context.run.config["repo_subdir"]
        base = manifest.slice("branch", "base_sha")
        base = base.merge("repo_subdir" => subdir) if subdir && !subdir.empty?
        base.merge(extras)
      end

      def create_worktree(context)
        run = context.run
        context.git.worktree(repo: Config::RepoLocation.git_root(run.config), path: context.worktree, branch: branch_for(run),
                             base: run.config["base"], fetch_ref: run.config["pr_base"])
      end

      def branch_for(run)
        BranchName.resolve(run.id, prefix: run.config["branch_prefix"], ticket_branch: run.state.dig("ticket", "branchName"))
      end

      def hydrate_worktree(context)
        Giraffe::Worktree::Hydrator.new(config: context.run.config, git: context.git, worktree: context.worktree).call
      end
    end
  end
end
