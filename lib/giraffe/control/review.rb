# frozen_string_literal: true

require_relative "../tickets"
require_relative "review_target"

module Giraffe
  class Control
    class Review
      Source = Data.define(:fetch)
      GITHUB_ORIGIN = ReviewTarget::GITHUB_ORIGIN
      FIELDS = %w[github_repo base pr_base runner model run_budget_usd store dry_run].freeze

      def self.project(config)
        config.data.slice(*FIELDS).merge("checks" => config["checks"].length,
                                         "backend" => backend(config), "destination" => destination(config))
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
        @ticket = checked_ticket(input["ticket"])
      end

      def call
        resolved = target.resolve(input["workflow_id"])
        input["action"] == "review" ? summary(resolved) : start(resolved)
      end

      private

      attr_reader :config, :input, :target, :ticket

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
         "base_sha" => resolved.sha, "fingerprint" => resolved.fingerprint(id, subject: ticket), "request_id" => id}
      end

      def start(resolved)
        resolved.validate_launch!(input) { ticket }
        controller = Controller.new(background: true, request_id: input["request_id"])
        controller.start(resolved.pinned_config, ticket: ticket).except("path")
      end
    end
  end
end
