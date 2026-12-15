# frozen_string_literal: true

require_relative "repository"

module Giraffe
  class Git < Repository
    def initialize(command: Command.new)
      super
      @checkouts = Checkouts.new(git: self, command: command)
    end

    # Checkouts run the project's own hooks, so one class holds how they are made and how they are removed.
    def worktree(**options) = @checkouts.worktree(**options)
    def at_commit(repo, sha, &block) = @checkouts.at_commit(repo, sha, &block)
  end
end

require_relative "git/checkouts"
