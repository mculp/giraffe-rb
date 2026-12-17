# frozen_string_literal: true

require "digest"
require_relative "check_record"
require_relative "ignored_checks"

module PrGraph
  module GitHub
    class Checks
      Observation = Data.define(:repository, :pr, :candidate, :wake)

      def initialize(transport, clock:, contract:, ignored_checks: [])
        @transport, @clock, @contract = transport, clock, contract
        @default_ignored = Array(ignored_checks)
      end

      def reconcile(pull, candidate_sha:, wake_id:, ignored_checks: nil)
        ignored = ignored_checks.nil? ? default_ignored : ignored_checks
        reconcile_observed(pull, candidate_sha: candidate_sha, wake_id: wake_id, ignored: ignored)
      rescue KeyError, JSON::ParserError => error
        fail!("malformed GitHub response: #{error.message}")
      end

      def reconcile_target(candidate_sha:, wake_id:, ignored_checks: nil, **target)
        reconcile(PrInput.pull(target), candidate_sha: candidate_sha, wake_id: wake_id, ignored_checks: ignored_checks)
      end

      private

      attr_reader :transport, :clock, :contract, :default_ignored

      def reconcile_observed(pull, candidate_sha:, wake_id:, ignored: default_ignored)
        observation = observe(pull, candidate: candidate_sha, wake: wake_id)
        rows = IgnoredChecks.filter_rows(check_rows(pull, candidate: candidate_sha), patterns: ignored)
        result = manifest(observation, series: CheckLineage.new(rows))
        contract.validate_ci!(result)
        result
      end

      def observe(pull, candidate:, wake:)
        fail!("candidate SHA is invalid") unless candidate.to_s.match?(EventLog::GIT_SHA)
        fail!("wake identity is invalid") unless wake.to_s.match?(EventLog::UUID)
        repository = transport.get(pull.repository)
        pr = current_pr(pull, candidate: candidate)
        Observation.new(repository, pr, candidate, wake)
      end

      def current_pr(pull, candidate:)
        row = transport.get(pull.endpoint)
        fail!("pull request head moved to #{row.dig('head', 'sha')}") unless row.dig("head", "sha") == candidate
        fail!("pull request is not open") unless row["state"] == "open"
        row
      end

      def check_rows(pull, candidate:)
        base = "#{pull.repository}/commits/#{candidate}"
        check_pages = pages("#{base}/check-runs?filter=all&per_page=100")
        status_pages = pages("#{base}/statuses?per_page=100")
        check_pages.flat_map { |page| page.fetch("check_runs", []) }.map { |row| CheckRecord.check(row, candidate: candidate) } +
          status_pages.flatten.map { |row| CheckRecord.status(row, candidate: candidate) }
      end

      def pages(endpoint)
        result = transport.pages(endpoint)
        fail!("paginated GitHub response must be an array") unless result.is_a?(Array)
        result
      end

      def manifest(observation, series:)
        {"schema_version" => 1, "observed_at" => clock.call.utc.iso8601(6), "repository_id" => observation.repository.fetch("node_id"),
         "pull_request_id" => observation.pr.fetch("node_id"), "pr_number" => observation.pr.fetch("number"),
         "candidate_sha" => observation.candidate, "wake_id" => observation.wake, "overall" => series.overall,
         "authoritative_run_ids" => series.run_ids, "checks" => series.rows}
      end

      def fail!(message) = raise(GitHubPrCi::AdapterError, message)
    end

    class CheckLineage
      def initialize(checks)
        @groups = checks.group_by { |row| row["logical_id"] }.transform_values { |rows| lineage(rows) }
      end

      def rows = groups.sort.flat_map(&:last)
      def run_ids = authoritative.map { |row| row.fetch("run_id") }.sort

      def overall
        return "pending" if authoritative.empty? || authoritative.any? { |row| row["state"] == "pending" }
        return "failed" if authoritative.any? { |row| %w[failed cancelled].include?(row["state"]) }
        "passed"
      end

      private

      attr_reader :groups

      def authoritative = groups.values.map(&:last)

      def lineage(rows)
        ordered = rows.sort_by { |row| [row["started_at"].to_s, row["completed_at"].to_s, row["run_id"]] }
        ordered.each_with_index.map do |row, index|
          row.merge("attempt" => index + 1, "supersedes_run_id" => index.zero? ? nil : ordered[index - 1]["run_id"])
        end
      end
    end
  end
end
