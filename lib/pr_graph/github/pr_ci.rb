# frozen_string_literal: true

require "time"
require_relative "../../../scripts/pr_ci_contract"
require_relative "command_runner"
require_relative "transport"
require_relative "publication"
require_relative "checks"

module PrGraph
  class GitHubPrCi
    class AdapterError < ContractError; end

    def initialize(runner: CommandRunner.new, clock: -> { Time.now.utc }, contract: PrCiContract.new)
      @transport = GitHub::Transport.new(runner)
      @publication = GitHub::Publication.new(transport, clock: clock, contract: contract)
      @checks = GitHub::Checks.new(transport, clock: clock, contract: contract)
    end

    def publish(**fields)
      publication.publish(GitHub::Publication::Request.new(**{pr_number: nil}.merge(fields)))
    rescue KeyError, JSON::ParserError => error
      malformed!(error)
    end

    def reconcile_pr(repo:, pr_number:)
      publication.reconcile(pull(repo, number: pr_number))
    rescue KeyError, JSON::ParserError => error
      malformed!(error)
    end

    def reconcile_ci(repo:, pr_number:, candidate_sha:, wake_id:)
      GitHub::PrInput.repo!(repo)
      GitHub::PrInput.number!(pr_number)
      checks.reconcile(GitHub::Pull.new(repo, pr_number), candidate_sha: candidate_sha, wake_id: wake_id)
    rescue KeyError, JSON::ParserError => error
      malformed!(error)
    end

    # Read just before updating the summary, in case the PR changed while the model worked.
    def read_pr_body(repo:, pr_number:, candidate_sha:)
      row = transport.get(pull(repo, number: pr_number).endpoint)
      unless row["state"] == "open" && row.dig("head", "sha") == candidate_sha
        raise AdapterError, "pull request changed before editing its description"
      end
      row["body"].to_s
    end

    def edit_pr_body(repo:, pr_number:, body_file:)
      target = pull(repo, number: pr_number)
      GitHub::PrInput.body!(body_file)
      transport.capture("gh", "pr", "edit", target.number.to_s, "--repo", repo, "--body-file", File.expand_path(body_file))
      {"pr_number" => target.number, "edited" => true}
    end

    private

    attr_reader :transport, :publication, :checks

    def pull(repo, number:)
      GitHub::PrInput.repo!(repo)
      GitHub::Pull.new(repo, GitHub::PrInput.number!(number))
    end

    def malformed!(error) = raise(AdapterError, "malformed GitHub response: #{error.message}")
  end
end
