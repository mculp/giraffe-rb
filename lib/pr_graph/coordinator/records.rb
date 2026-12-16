# frozen_string_literal: true

module PrGraph
  class Coordinator
    Identity = Data.define(:execution_path, :run_id, :session)
    Attempt = Data.define(:node, :attempt_id)
    Publication = Data.define(:pr, :candidate_sha)
    Replacement = Data.define(:stale, :replacement, :reason)
    Closure = Data.define(:state, :final_fingerprint, :recovery, :coverage)
    CoverageResult = Data.define(:impact, :disposition)
    OutputExpectation = Data.define(:head_sha, :replay_legacy_build)
    Review = Data.define(:pass, :worktree)

    class Completion
      attr_reader :findings, :publication, :disposition, :cancel_live_wakes

      def initialize(findings: 0, publication: nil, disposition: nil, cancel_live_wakes: false)
        @findings = findings
        @publication = publication
        @disposition = disposition
        @cancel_live_wakes = cancel_live_wakes
        freeze
      end
    end

    class Failure
      attr_reader :reason, :failure_id, :revision, :findings

      def initialize(reason:, failure_id:, revision:, findings: 1)
        @reason = reason
        @failure_id = failure_id
        @revision = revision
        @findings = findings
        freeze
      end
    end

    class WakeTransition
      attr_reader :kind, :state, :wake_id

      def initialize(kind:, state:, wake_id: nil)
        @kind = kind
        @state = state
        @wake_id = wake_id
        freeze
      end
    end
  end
end
