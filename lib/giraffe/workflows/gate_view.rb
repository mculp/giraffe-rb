# frozen_string_literal: true

module Giraffe
  module Workflows
    # What the operator decides on: the exact candidate, a diff summary and a
    # digest of the verification evidence. No journal paths or credentials.
    class GateView
      def initialize(context:, record:)
        @context, @record = context, record
      end

      def to_h
        {"diff_summary" => diff_summary, "verification_sha256" => verification_digest}
      end

      private

      attr_reader :context, :record

      def diff_summary
        return unless record["candidate_sha"]
        summary = context.git.call(context.worktree, "diff", "--shortstat", "#{context.base_sha}...#{record['candidate_sha']}", "--")
        summary.empty? ? nil : summary
      rescue Error, SystemCallError
        nil
      end

      def verification_digest
        context.artifact_record("verification")["content_sha256"]
      rescue Error, KeyError
        nil
      end
    end
  end
end
