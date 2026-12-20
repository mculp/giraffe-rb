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
        context.put("worktree_manifest", content: manifest.slice("branch", "base_sha").merge(extras))
        context.finish
      end

      private

      def create_worktree(context)
        run = context.run
        context.git.worktree(repo: Config::RepoLocation.git_root(run.config), path: context.worktree, branch: "codex/giraffe-#{run.id}", base: run.config["base"])
      end

      def hydrate_worktree(context)
        Giraffe::Worktree::Hydrator.new(config: context.run.config, git: context.git, worktree: context.worktree).call
      end
    end
  end
end
