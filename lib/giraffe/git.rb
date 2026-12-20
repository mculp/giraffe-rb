# frozen_string_literal: true

require_relative "repository"

module Giraffe
  class Git < Repository
    def writer_state(repo) = WriterState.new(git: self, identity: identity(repo)).call(repo)

    # Checkouts run the project's own hooks unless checkout_hooks is refuse.
    def worktree(**options) = checkouts.worktree(**options)

    def at_commit(repo, *extra, sha: nil, &block)
      target = sha.nil? && extra.one? ? extra.first : sha
      raise ArgumentError, "missing keyword: :sha" if target.nil?
      checkouts.at_commit(repo, sha: target, &block)
    end

    private

    attr_reader :checkouts

    def post_initialize(checkout_hooks: nil, on_proof_checkout: nil)
      @checkouts = Checkouts.new(git: self, command: command, checkout_hooks: checkout_hooks, on_proof_checkout: on_proof_checkout)
    end
  end
end

require_relative "git/checkouts"
require_relative "git/config_entries"
require_relative "git/writer_state"
