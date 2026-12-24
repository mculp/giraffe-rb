# frozen_string_literal: true

require "forwardable"
require "time"
require_relative "../../../scripts/pr_ci_contract"
require_relative "command_runner"
require_relative "transport"
require_relative "publication"
require_relative "checks"
require_relative "check_logs"
require_relative "description"
require_relative "risk_note"

module PrGraph
  # GitHub adapter for pull-request delivery state.
  class GitHubPrCi
    extend Forwardable

    class AdapterError < ContractError; end

    def_delegator :publication, :publish_fields, :publish
    def_delegator :publication, :reconcile_target, :reconcile_pr
    def_delegator :checks, :reconcile_target, :reconcile_ci

    def initialize(runner: CommandRunner.new, clock: -> { Time.now.utc }, contract: PrCiContract.new, ignored_checks: [])
      @transport = GitHub::Transport.new(runner)
      @publication = GitHub::Publication.new(transport, clock: clock, contract: contract)
      @checks = GitHub::Checks.new(transport, clock: clock, contract: contract, ignored_checks: ignored_checks)
    end

    def description = @description ||= GitHub::Description.new(transport)
    def risk_note = @risk_note ||= GitHub::RiskNote.new(transport)
    def failed_check_log(repo:, check:) = check_logs.fetch(repo: repo, check: check)

    private

    attr_reader :transport, :publication, :checks

    def check_logs = @check_logs ||= GitHub::CheckLogs.new(transport)
  end
end
