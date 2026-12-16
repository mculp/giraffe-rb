# frozen_string_literal: true

module PrGraph
  module Contracts
    class CiChecks
      CHECK_KEYS = %w[attempt completed_at details_url head_sha logical_id provider provider_identity revision run_id started_at state supersedes_run_id terminal].freeze
      CHECK_STATES = %w[pending passed failed cancelled].freeze

      def initialize(checks:)
        @checks = checks
      end

      def authoritative(runs, candidate_sha:)
        groups = grouped(runs, candidate_sha: candidate_sha)
        groups.values.map { |checks| latest!(checks) }
      end

      private

      attr_reader :checks

      def grouped(runs, candidate_sha:)
        runs.each_with_index.with_object({}) do |(check, index), indexed|
          validate_check!(check, candidate_sha: candidate_sha, label: "CI check #{index + 1}")
          index_check!(indexed, check: check)
        end.values.group_by { |check| check["logical_id"] }
      end

      def index_check!(indexed, check:)
        id = check["run_id"]
        checks.fail!("duplicate CI run_id #{id}") if indexed.key?(id)
        indexed[id] = check
      end

      def latest!(runs)
        ordered = runs.sort_by { |check| check["attempt"] }
        validate_lineages!(ordered)
        ordered.last
      end

      def validate_lineages!(ordered)
        ordered.each_with_index do |check, index|
          parent = index.zero? ? nil : ordered[index - 1]["run_id"]
          validate_lineage!(check, index: index, parent: parent)
        end
      end

      def validate_lineage!(check, index:, parent:)
        checks.fail!("CI attempts must be contiguous for #{check['logical_id']}") unless check["attempt"] == index + 1
        checks.fail!("CI rerun lineage is broken for #{check['run_id']}") unless check["supersedes_run_id"] == parent
      end

      def validate_check!(check, candidate_sha:, label:)
        checks.exact_keys!(check, fields: CHECK_KEYS, label: label)
        validate_identity!(check, candidate_sha: candidate_sha)
        validate_state!(check)
        validate_details!(check)
      end

      def validate_identity!(check, candidate_sha:)
        %w[provider provider_identity logical_id run_id revision].each { |field| checks.identity!(check[field], label: "CI check #{field}") }
        checks.fail!("CI check attempt is invalid") unless check["attempt"].is_a?(Integer) && check["attempt"].positive?
        checks.git_sha!(check["head_sha"], label: "CI check head_sha")
        checks.fail!("stale CI status does not match the candidate SHA") unless check["head_sha"] == candidate_sha
      end

      def validate_state!(check)
        checks.fail!("CI check state is invalid") unless CHECK_STATES.include?(check["state"])
        expected_terminal = check["state"] != "pending"
        checks.fail!("CI check terminal flag disagrees with state") unless check["terminal"] == expected_terminal
      end

      def validate_details!(check)
        checks.identity!(check["supersedes_run_id"], label: "CI supersedes_run_id") if check["supersedes_run_id"]
        checks.timestamp!(check["started_at"], label: "CI check started_at") if check["started_at"]
        checks.timestamp!(check["completed_at"], label: "CI check completed_at") if check["completed_at"]
        checks.identity!(check["details_url"], label: "CI details_url") if check["details_url"]
      end
    end
  end
end
