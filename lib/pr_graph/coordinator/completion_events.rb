# frozen_string_literal: true

module PrGraph
  class Coordinator
    class CompletionEvents
      include Component

      def completion_payloads(closing, completion:, current_candidate:)
        payloads = []
        quality = quality_event(closing, findings: completion.findings)
        payloads << quality if quality
        payloads.concat(terminal_events(closing, publication: completion.publication, current_candidate: current_candidate))
        payloads
      end

      def completion_recovery(completion)
        recovery = {"command" => "complete", "findings" => completion.findings}
        recovery.merge!(publication_recovery(completion.publication))
        recovery["disposition"] = completion.disposition if completion.disposition
        recovery
      end

      private

      def quality_event(closing, findings:)
        kind = runtime.run_policy.node_policy(closing.node).fetch("outcome_kind")
        return passing_outcome(closing, kind: kind, findings: findings) if kind

        error!("findings are valid only for a quality node") if findings != 0
      end

      def passing_outcome(closing, kind:, findings:)
        error!("findings must be a non-negative integer") unless findings.is_a?(Integer) && findings >= 0
        {"e" => "outcome", "kind" => kind, "attempt_id" => closing.attempt_id, "pass" => true, "n" => findings}
      end

      def terminal_events(closing, publication:, current_candidate:)
        events = []
        events << publish_event(publication) if closing.node == "PUBLISH"
        events << closing.done_event
        events << {"e" => "done", "candidate_sha" => current_candidate} if closing.node == "DONE"
        events
      end

      def publish_event(publication)
        {"e" => "publish", "pr" => publication.pr.to_i, "candidate_sha" => publication.candidate_sha}
      end

      def publication_recovery(publication)
        return {} unless publication

        args = {}
        args["pr"] = publication.pr.to_i if publication.pr
        args["candidate_sha"] = publication.candidate_sha if publication.candidate_sha
        args
      end
    end
  end
end
