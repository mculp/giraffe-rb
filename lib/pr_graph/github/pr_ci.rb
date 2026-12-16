# frozen_string_literal: true

require "forwardable"
require "time"
require_relative "../../../scripts/pr_ci_contract"
require_relative "command_runner"
require_relative "transport"
require_relative "publication"
require_relative "checks"
require_relative "description"

module PrGraph
  # GitHub adapter for pull-request delivery state.
  class GitHubPrCi
    extend Forwardable

    class AdapterError < ContractError; end

    def_delegator :publication, :publish_fields, :publish
    def_delegator :publication, :reconcile_target, :reconcile_pr
    def_delegator :checks, :reconcile_target, :reconcile_ci

    def initialize(runner: CommandRunner.new, clock: -> { Time.now.utc }, contract: PrCiContract.new)
      @transport = GitHub::Transport.new(runner)
      @publication = GitHub::Publication.new(transport, clock: clock, contract: contract)
      @checks = GitHub::Checks.new(transport, clock: clock, contract: contract)
    end

    def description = @description ||= GitHub::Description.new(transport)

    private

    attr_reader :transport, :publication, :checks
  end
end
