# frozen_string_literal: true

module PrGraph
  class Coordinator
    class ResultRecovery
      include Component

      def validate_result_recovery!(result, attempt_id:)
        recovery = result["recovery"]
        return if !recovery && result["state"] != "deferred"

        error!("coordinator result recovery is invalid for #{attempt_id}") unless recovery.is_a?(Hash)
        return validate_delivery_deferral!(result, recovery: recovery, attempt_id: attempt_id) if result["state"] == "deferred"

        validate_recovery!(result, recovery: recovery, attempt_id: attempt_id)
      end

      private

      def validate_delivery_deferral!(result, recovery:, attempt_id:)
        return if result["node"] == "DONE" && recovery.keys.sort == %w[command gate] &&
                  recovery["command"] == "defer_delivery" && DELIVERY_REFRESH.key?(recovery["gate"])

        error!("coordinator delivery deferral is invalid for #{attempt_id}")
      end

      def validate_recovery!(result, recovery:, attempt_id:)
        command = result["state"] == "completed" ? "complete" : "fail"
        error!("coordinator result recovery command mismatch for #{attempt_id}") unless recovery["command"] == command
        error!("coordinator result recovery findings are invalid for #{attempt_id}") unless recovery["findings"].is_a?(Integer) && recovery["findings"] >= 0
        return validate_completion!(recovery, node: result["node"], attempt_id: attempt_id) if command == "complete"

        validate_failure!(recovery, attempt_id: attempt_id)
      end

      def validate_completion!(recovery, node:, attempt_id:)
        allowed = %w[command findings pr candidate_sha disposition]
        error!("coordinator result completion recovery has unknown fields for #{attempt_id}") unless (recovery.keys - allowed).empty?
        validate_publication!(recovery, node: node, attempt_id: attempt_id)
        validate_disposition!(recovery, node: node, attempt_id: attempt_id)
      end

      def validate_publication!(recovery, node:, attempt_id:)
        if node == "PUBLISH"
          error!("coordinator result publish recovery is incomplete for #{attempt_id}") unless publication?(recovery)
        elsif recovery.key?("pr") || recovery.key?("candidate_sha")
          error!("coordinator result recovery carries publish arguments for #{attempt_id}")
        end
      end

      def publication?(recovery)
        recovery["pr"].is_a?(Integer) && recovery["pr"].positive? &&
          recovery["candidate_sha"].is_a?(String) && recovery["candidate_sha"].match?(EventLog::GIT_SHA)
      end

      def validate_disposition!(recovery, node:, attempt_id:)
        if node == "DONE"
          error!("coordinator result DONE recovery is missing disposition") unless recovery["disposition"].is_a?(Hash)
        elsif recovery.key?("disposition")
          error!("coordinator result recovery carries DONE disposition for #{attempt_id}")
        end
      end

      def validate_failure!(recovery, attempt_id:)
        required = %w[reason failure_id revision]
        allowed = %w[command reason findings failure_id revision]
        error!("coordinator result failure recovery has unknown fields for #{attempt_id}") unless (recovery.keys - allowed).empty?
        error!("coordinator result failure recovery is incomplete for #{attempt_id}") unless required.all? { |field| nonempty?(recovery[field]) }
        validate_failure_identity!(recovery, attempt_id: attempt_id)
      end

      def validate_failure_identity!(recovery, attempt_id:)
        error!("coordinator result failure findings are invalid for #{attempt_id}") unless recovery["findings"].positive?
        runtime.failure_log.validate_identity!(recovery.fetch("failure_id"), recovery.fetch("revision"))
      end

      def nonempty?(value)
        value.is_a?(String) && !value.empty?
      end
    end
  end
end
