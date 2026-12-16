# frozen_string_literal: true

require_relative "../tickets"
require_relative "../git"
require_relative "../workflows/adopt_pr"
require_relative "pull_request"
require_relative "pull_request_fetch"

module Giraffe
  class Control
    # Review and start independently resolve the target. Pin the approved
    # commit in the run's config so a later fetch cannot move WORKTREE.
    class Review
      Source = Data.define(:fetch)
      GITHUB_ORIGIN = %r{\A(?:https?://(?:[^/@]+@)?github\.com/|(?:ssh://)?git@github\.com[:/]|ssh://git@ssh\.github\.com:443/)([^/\s]+/[^/\s]+)\z}i
      FIELDS = %w[github_repo base pr_base runner model run_budget_usd store dry_run].freeze
      REVIEW_KEYS = %w[action ticket pull_request workflow_id].freeze
      START_KEYS = (REVIEW_KEYS + %w[request_id fingerprint]).freeze

      def self.project(config)
        config.data.slice(*FIELDS).merge("checks" => config["checks"].length,
                                         "backend" => backend(config), "destination" => destination(config))
      end

      # Local storage keeps everything on this machine and never claims Temper.
      def self.backend(config)
        return "local" if config["store"] == "local"
        config.data.fetch("backend", Backends::DEFAULT)
      end

      # A Temper context reference or a SQLite file name; never a host path or credential.
      def self.destination(config)
        return "This machine" if config["store"] == "local"
        return File.basename(config["database"] || "giraffe.sqlite3") if backend(config) == "sqlite"
        config["context"]
      end

      def initialize(config, input)
        @config, @input, @git = config, input, Git.new
        validate_input!
      end

      def call
        @workflow = Workflows::Library.new(@config).resolve(@input["workflow_id"])
        validate_workflow!
        resolve_target
        verify_environment
        @input["action"] == "review" ? summary : start
      end

      private

      def validate_input!
        allowed = @input["action"] == "review" ? REVIEW_KEYS : START_KEYS
        raise Refusal, "invalid" unless (@input.keys - allowed).empty?
        raise Refusal, "invalid" unless @input.key?("ticket") ^ @input.key?("pull_request")
      end

      def validate_workflow!
        adopted = Workflows::AdoptPr.adopted?(@workflow)
        raise Workflows::Invalid, "Use Adopt PR to review a pull request." if @input.key?("pull_request") && !adopted
        raise Workflows::Invalid, "Adopt PR requires a pull request." if @input.key?("ticket") && adopted
      end

      def resolve_target
        return resolve_pull_request if @input.key?("pull_request")
        @ticket = ticket(@input["ticket"])
        @sha = resolve
      end

      def resolve_pull_request
        @ticket, @pull_request = PullRequest.new(@config).resolve(@input["pull_request"])
        @sha = @pull_request.fetch("head_sha")
      end

      def verify_environment
        verify_origin if @config["runner"] == "claude"
        verify_checkout
      end

      def ticket(raw)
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

      def resolve
        @git.resolve_commit(@config["repo"], @config["base"])
      rescue Error
        raise Refusal, "base"
      end

      def verify_origin
        url = @git.call(@config["repo"], "remote", "get-url", "--push", "--all", "origin")
        name = url[GITHUB_ORIGIN, 1]
        raise Refusal, "origin" unless name&.delete_suffix(".git")&.casecmp?(@config["github_repo"])
      rescue Error
        raise Refusal, "origin"
      end

      def verify_checkout
        @git.clean!(@config["repo"])
      rescue Error
        raise Refusal, "dirty"
      end

      def fingerprint(id) = Digest::SHA256.hexdigest(JSON.generate([id, @config.data, @ticket, @sha, @workflow["digest"]]))

      def summary
        id = SecureRandom.uuid
        {"project" => self.class.project(@config), "ticket" => @ticket.slice("id", "title"), "workflow" => @workflow,
         "base_sha" => @sha, "pull_request" => @pull_request, "fingerprint" => fingerprint(id), "request_id" => id}.compact
      end

      def start
        verify_start!
        PullRequestFetch.new(@config, @git, @pull_request).ensure_commits! if @pull_request
        pinned = Config.new(@config.data.merge("base" => @sha), resolved: true)
        Controller.new(background: true, request_id: @input["request_id"]).start(pinned.pinned(@workflow), @ticket).except("path")
      end

      def verify_start!
        raise Refusal, "dry_run" if @config["dry_run"]
        raise Refusal, "invalid" unless PrGraph::EventLog::UUID.match?(@input["request_id"].to_s)
        raise Refusal, "changed" unless @input["fingerprint"] == fingerprint(@input["request_id"])
      end
    end
  end
end
