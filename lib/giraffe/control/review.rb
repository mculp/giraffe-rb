# frozen_string_literal: true

require_relative "../tickets"
require_relative "../workflows/adopt_pr"
require_relative "pull_request"
require_relative "pull_request_fetch"
require_relative "review_target"

module Giraffe
  class Control
    class Review
      Source = Data.define(:fetch)
      GITHUB_ORIGIN = ReviewTarget::GITHUB_ORIGIN
      FIELDS = %w[github_repo base pr_base runner model run_budget_usd store dry_run].freeze
      REVIEW_KEYS = %w[action ticket pull_request workflow_id].freeze
      START_KEYS = (REVIEW_KEYS + %w[request_id fingerprint]).freeze

      def self.project(config)
        base = config.data.slice(*FIELDS).merge("checks" => config["checks"].length,
                                                "backend" => backend(config), "destination" => destination(config))
        subdir = config["repo_subdir"]
        subdir && !subdir.empty? ? base.merge("repo_subdir" => subdir) : base
      end

      def self.backend(config)
        return "local" if config["store"] == "local"
        config.data.fetch("backend", Backends::DEFAULT)
      end

      # A Temper context reference or a SQLite file name keeps the host path private.
      def self.destination(config)
        return "This machine" if config["store"] == "local"
        return File.basename(config.data.fetch("database", nil) || "giraffe.sqlite3") if backend(config) == "sqlite"
        config["context"]
      end

      def initialize(config, input:, target: ReviewTarget.new(config))
        @config, @input, @target = config, input, target
        validate_input!
      end

      def call
        plan = target.workflow(input["workflow_id"])
        validate_workflow!(plan)
        resolved = resolve_target(plan)
        input["action"] == "review" ? summary(resolved) : start(resolved)
      end

      private

      attr_reader :config, :input, :target, :ticket, :pull_request

      def validate_input!
        allowed = input["action"] == "review" ? REVIEW_KEYS : START_KEYS
        raise Refusal, "invalid" unless (input.keys - allowed).empty?
        raise Refusal, "invalid" unless input.key?("ticket") ^ input.key?("pull_request")
      end

      def validate_workflow!(plan)
        adopted = Workflows::AdoptPr.adopted?(plan)
        raise Workflows::Invalid, "Use Adopt PR to review a pull request." if input.key?("pull_request") && !adopted
        raise Workflows::Invalid, "Adopt PR requires a pull request." if input.key?("ticket") && adopted
      end

      def resolve_target(plan)
        return resolve_pull_request(plan) if input.key?("pull_request")
        @ticket = checked_ticket(input["ticket"])
        target.resolve_for(plan)
      end

      def resolve_pull_request(plan)
        @ticket, @pull_request = PullRequest.new(config).resolve(input["pull_request"])
        target.resolve_for(plan, sha: pull_request.fetch("head_sha"))
      end

      def checked_ticket(raw)
        raise Refusal, "ticket" unless raw.is_a?(Hash) && raw["id"].to_s.match?(/\A[A-Z][A-Z0-9_]*-[1-9][0-9]*\z/)
        data = validate_ticket(raw)
        raise Refusal, "sensitive" if PrGraph::ContentScan.violation(data, JSON.generate(data))
        data
      end

      def validate_ticket(raw)
        raise Refusal, "ticket" if raw["url"] && !raw["url"].is_a?(String)
        Tickets::Validated.new(Source.new(raw.slice("id", "title", "description", "url"))).fetch
      rescue Error
        raise Refusal, "ticket"
      end

      def summary(resolved)
        id = SecureRandom.uuid
        {"project" => self.class.project(config), "ticket" => ticket.slice("id", "title"), "workflow" => resolved.workflow,
         "base_sha" => resolved.sha, "pull_request" => pull_request, "fingerprint" => resolved.fingerprint(id, subject: ticket),
         "request_id" => id}.compact
      end

      def start(resolved)
        resolved.validate_launch!(input) { ticket }
        PullRequestFetch.new(config, git: target.git, pull_request: pull_request).ensure_commits! if pull_request
        controller = Controller.new(background: true, request_id: input["request_id"])
        controller.start(resolved.pinned_config, ticket: ticket).except("path")
      end
    end
  end
end
