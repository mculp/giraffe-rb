# frozen_string_literal: true

module PrGraph
  module Contracts
    class SeedManifest
      MANIFEST_KEYS = %w[candidate_sha cleanup error observed_at run_id runner scenarios schema_version script_sha256 status target].freeze
      RUNNER_KEYS = %w[command exit_status invocation_count stderr_sha256 stdout_sha256].freeze
      ERROR_KEYS = %w[class message].freeze
      MANIFEST_STATUSES = %w[prepared no_op running succeeded failed uncertain].freeze

      def initialize(checks:, target:, cleanup:, results:)
        @checks = checks
        @target = target
        @cleanup = cleanup
        @results = results
      end

      def validate!(manifest)
        validate_header!(manifest)
        validate_details!(manifest)
        results.validate!(manifest.fetch("scenarios"), run_id: manifest.fetch("run_id"))
        validate_execution!(manifest)
        cleanup.validate_state!(manifest.fetch("cleanup"), status: manifest.fetch("status"))
      end

      private

      attr_reader :checks, :target, :cleanup, :results

      def validate_header!(manifest)
        checks.exact_keys!(manifest, fields: MANIFEST_KEYS, label: "seed manifest")
        checks.fail!("seed manifest schema_version must be 1") unless manifest["schema_version"] == 1
        validate_identity!(manifest)
        target.validate!(manifest["target"])
        checks.fail!("seed manifest status is invalid") unless MANIFEST_STATUSES.include?(manifest["status"])
      end

      def validate_identity!(manifest)
        checks.uuid!(manifest["run_id"], label: "seed manifest run_id")
        checks.git_sha!(manifest["candidate_sha"], label: "seed manifest candidate_sha")
        checks.sha256!(manifest["script_sha256"], label: "seed manifest script_sha256")
        checks.timestamp!(manifest["observed_at"], label: "seed manifest observed_at")
      end

      def validate_details!(manifest)
        validate_runner!(manifest["runner"])
        cleanup.validate!(manifest["cleanup"])
        validate_error!(manifest["error"])
      end

      def validate_execution!(manifest)
        status = manifest.fetch("status")
        runner = manifest.fetch("runner")
        validate_invocations!(runner, status: status, error: manifest["error"])
        validate_execution_result!(status, runner: runner, error: manifest["error"])
        validate_no_op!(manifest) if status == "no_op"
      end

      def validate_invocations!(runner, status:, error:)
        count = runner["invocation_count"]
        return validate_unexecuted!(count, error: error) if %w[prepared no_op].include?(status)

        checks.fail!("executed seed manifest must record exactly one runner invocation") unless count == 1
      end

      def validate_unexecuted!(count, error:)
        checks.fail!("unexecuted seed manifest cannot record a runner invocation") unless count.zero?
        checks.fail!("unexecuted seed manifest cannot carry an error") if error
      end

      def validate_execution_result!(status, runner:, error:)
        checks.fail!("successful seed manifest cannot carry an error") if status == "succeeded" && error
        checks.fail!("failed or uncertain seed manifest must carry an error") if %w[failed uncertain].include?(status) && error.nil?
        checks.fail!("successful seed must have a zero runner exit status") if status == "succeeded" && runner["exit_status"] != 0
      end

      def validate_no_op!(manifest)
        checks.fail!("no-op seed manifest cannot require cleanup") if manifest.dig("cleanup", "required")
        checks.fail!("no-op seed manifest has active scenarios") if manifest["scenarios"].any? { |result| result["status"] != "skipped" }
      end

      def validate_runner!(runner)
        checks.exact_keys!(runner, fields: RUNNER_KEYS, label: "seed runner")
        checks.array!(runner["command"], label: "seed runner command").each { |part| checks.identity!(part, label: "seed runner command part") }
        validate_runner_status!(runner)
        %w[stdout_sha256 stderr_sha256].each { |field| checks.sha256!(runner[field], label: "seed runner #{field}") if runner[field] }
      end

      def validate_runner_status!(runner)
        unless runner["exit_status"].nil? || runner["exit_status"].is_a?(Integer)
          checks.fail!("seed runner exit_status must be an integer or null")
        end
        checks.fail!("seed runner invocation_count must be zero or one") unless [0, 1].include?(runner["invocation_count"])
      end

      def validate_error!(error)
        return if error.nil?

        checks.exact_keys!(error, fields: ERROR_KEYS, label: "seed error")
        %w[class message].each { |field| checks.identity!(error[field], label: "seed error #{field}") }
      end
    end
  end
end
