# frozen_string_literal: true

module PrGraph
  module GitHub
    class CheckRecord
      Identity = Data.define(:provider, :identity, :logical_id, :run_id)
      Result = Data.define(:state, :started, :completed, :url)

      def self.check(row, candidate:)
        validate_sha!(row["head_sha"], candidate: candidate, label: "check run #{row['id']}")
        provider = check_provider(row.fetch("app", nil) || {})
        identity = Identity.new("github-check", provider, "check:#{provider}:#{row.fetch('name')}", "check-run:#{row.fetch('id')}")
        result = Result.new(check_state(row), row["started_at"], row["completed_at"], row["details_url"])
        new(row, identity: identity, result: result, candidate: candidate).to_h
      end

      # The combined status is keyed by context, regardless of which user posted it.
      def self.status(row, candidate:)
        validate_sha!(row["sha"], candidate: candidate, label: "commit status #{row['id']}")
        provider = status_provider(row.fetch("creator", nil) || {})
        identity = Identity.new("github-status", provider, "status:#{row.fetch('context')}", "status:#{row.fetch('id')}")
        new(row, identity: identity, result: status_result(row), candidate: candidate).to_h
      end

      def initialize(row, identity:, result:, candidate:)
        @row, @identity, @result, @candidate = row, identity, result, candidate
      end

      def to_h
        {"provider" => identity.provider, "provider_identity" => identity.identity, "logical_id" => identity.logical_id, "run_id" => identity.run_id,
         "attempt" => 0, "revision" => Digest::SHA256.hexdigest(JSON.generate(row.sort.to_h)), "head_sha" => candidate,
         "state" => result.state, "terminal" => result.state != "pending", "supersedes_run_id" => nil,
         "started_at" => result.started, "completed_at" => result.completed, "details_url" => result.url}
      end

      private

      attr_reader :row, :identity, :result, :candidate

      def self.validate_sha!(sha, candidate:, label:)
        raise GitHubPrCi::AdapterError, "stale #{label} belongs to #{sha}" if sha && sha != candidate
      end

      def self.check_provider(app) = app.fetch("node_id", nil) || app["id"]&.to_s || app.fetch("slug", nil) || "github"
      def self.status_provider(creator) = creator.fetch("node_id", nil) || creator["id"]&.to_s || creator.fetch("login", nil) || "github"

      def self.check_state(check)
        return "pending" unless check["status"] == "completed"
        return "passed" if %w[success neutral skipped].include?(check["conclusion"])
        return "cancelled" if %w[cancelled stale].include?(check["conclusion"])
        "failed"
      end

      def self.status_result(row)
        state = {"success" => "passed", "pending" => "pending"}.fetch(row.fetch("state"), "failed")
        completed = row["updated_at"] if %w[success failure error].include?(row["state"])
        Result.new(state, row["created_at"], completed, row["target_url"])
      end

      private_class_method :validate_sha!, :check_provider, :status_provider, :check_state, :status_result
    end
  end
end
