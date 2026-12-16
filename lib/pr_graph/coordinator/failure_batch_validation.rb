# frozen_string_literal: true

module PrGraph
  class Coordinator
    class FailureBatchValidation
      include Component

      def validate!(batch, findings:)
        validate_fields!(batch)
        ids = batch["failures"].map { |group| validate_group!(group, findings: findings, candidate: batch["candidate_sha"]) }
        error!("failure batch contains duplicate identities") unless ids.uniq == ids
      end

      private

      def validate_fields!(batch)
        error!("failure batch must be a JSON object") unless batch.is_a?(Hash)
        error!("failure batch fields are invalid") unless batch.keys.sort == %w[batch_id candidate_sha failures]
        error!("failure batch id is invalid") unless batch["batch_id"].is_a?(String) && batch["batch_id"].match?(EventLog::UUID)
        error!("failure batch candidate is invalid") unless batch["candidate_sha"].is_a?(String) && batch["candidate_sha"].match?(EventLog::GIT_SHA)
        error!("failure batch must not be empty") unless batch["failures"].is_a?(Array) && batch["failures"].any?
      end

      def validate_group!(group, findings:, candidate:)
        error!("failure batch group is invalid") unless valid_group?(group)
        group["occurrence_ids"].each do |id|
          validate_occurrence!(id, finding: findings[id], failure_id: group["failure_id"], candidate: candidate)
        end
        group["failure_id"]
      end

      def valid_group?(group)
        return false unless group.is_a?(Hash) && group.keys.sort == %w[failure_id occurrence_ids]

        id = group["failure_id"]
        occurrences = group["occurrence_ids"]
        id.is_a?(String) && id.match?(FailureLog::ID) && occurrences.is_a?(Array) && occurrences.any? && occurrences.uniq == occurrences
      end

      def validate_occurrence!(id, finding:, failure_id:, candidate:)
        error!("failure batch references unknown occurrence #{id}") unless finding
        error!("failure batch identity does not match occurrence") unless finding["failure_id"] == failure_id
        error!("failure batch mixes candidate SHAs") unless finding["candidate_sha"] == candidate
      end
    end
  end
end
