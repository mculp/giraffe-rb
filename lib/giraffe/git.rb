# frozen_string_literal: true

require_relative "repository"

module Giraffe
  class Git < Repository
    def initialize(command: Command.new, checkout_hooks: nil)
      super(command: command)
      @checkouts = Checkouts.new(git: self, command: command, checkout_hooks: checkout_hooks)
    end

    # Checkouts run the project's own hooks unless checkout_hooks is refuse.
    def worktree(**options) = @checkouts.worktree(**options)
    def at_commit(repo, sha, &block) = @checkouts.at_commit(repo, sha, &block)
  end
end

require_relative "git/checkouts"
