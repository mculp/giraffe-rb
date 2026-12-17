# frozen_string_literal: true

require "json"
require_relative "../command"
require_relative "../tickets"
require_relative "../../../scripts/content_scan"
require_relative "../../../scripts/github_feedback"
require_relative "pull_request_context"
require_relative "pull_request_verifier"

module Giraffe
  class Control
    # Resolves an open same-repo GitHub pull request via trusted configuration
    # and gh, applying the ticket size and secret guards before fingerprinting.
    class PullRequest
      VIEW_FIELDS = %w[number state url title body baseRefOid headRefOid baseRefName headRefName
                       isCrossRepository headRepository headRepositoryOwner comments reviews].join(",").freeze

      def initialize(config, command: Command.new)
        @config, @command = config, command
        @verifier = PullRequestVerifier.new(config, command: command)
      end

      def resolve(raw)
        number = verifier.parse_request(raw)
        pr = view_pr(number)
        meta = verifier.verify!(pr, number: number)
        threads = fetch_threads(meta["repository"], number: number)
        [build_ticket(pr, meta: meta, threads: threads), meta]
      end

      private

      attr_reader :config, :command, :verifier

      def view_pr(number) = gh("pr", "view", number.to_s, "--repo", config["github_repo"], "--json", VIEW_FIELDS)

      def fetch_threads(repo, number:)
        owner, name = repo.split("/", 2)
        pages = gh("api", "graphql", "--paginate", "--slurp", "-f", "query=#{PrGraph::GitHubFeedback::THREAD_QUERY}",
                   "-f", "owner=#{owner}", "-f", "name=#{name}", "-F", "number=#{number}")
        raise Refusal, "pull_request" unless pages.is_a?(Array) && pages.any? && pages.all?(Hash)
        pages.flat_map { |page| page_threads(page) }
      end

      def page_threads(page)
        raise Refusal, "pull_request" if page["errors"].is_a?(Array) && page["errors"].any?
        extract_nodes(page)
      end

      def extract_nodes(page)
        nodes = page.dig("data", "repository", "pullRequest", "reviewThreads", "nodes")
        raise Refusal, "pull_request" unless nodes.is_a?(Array) && nodes.all? { |node| valid_thread?(node) }
        nodes
      rescue TypeError
        raise Refusal, "pull_request"
      end

      def valid_thread?(node)
        return false unless node.is_a?(Hash) && node["comments"].is_a?(Hash)
        comments = node["comments"]["nodes"]
        comments.is_a?(Array) && comments.all?(Hash) && comments.size == node["comments"].fetch("totalCount", comments.size)
      end

      def gh(*args)
        bin = config.fetch("gh_bin", "gh")
        JSON.parse(command.run!([bin, *args], cwd: config["repo"], timeout: 30))
      rescue Error, JSON::ParserError, SystemCallError
        raise Refusal, "pull_request"
      end

      def build_ticket(pr, meta:, threads:)
        raw = {"id" => "PR-#{meta['number']}", "title" => pr["title"],
               "description" => PullRequestContext.format(pr, threads: threads), "url" => pr["url"], "pull_request" => meta}
        data = validate_ticket(raw)
        raise Refusal, "sensitive" if PrGraph::ContentScan.violation(data, JSON.generate(data))
        data
      end

      def validate_ticket(raw)
        Tickets::Validated.new(Review::Source.new(raw)).fetch
      rescue Error
        raise Refusal, "pull_request"
      end
    end
  end
end
