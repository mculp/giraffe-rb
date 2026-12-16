# frozen_string_literal: true

module PrGraph
  class Coordinator
    class RunState
      include Component

      def load_state(verify_blobs: true)
        events = execution_events
        artifacts = recorded_artifacts(events, verify_blobs: verify_blobs)
        state = build_event_projection(events).to_h.merge("artifacts" => artifacts)
        add_validated_projections(state, verify_blobs: verify_blobs)
      end

      private

      def execution_events
        events = runtime.event_log.validate_file!(runtime.execution_path)
        error!("run identity does not match active state") unless events.first["run_id"] == runtime.run_id
        error!("conversation identity does not match active state") unless events.first["session"] == runtime.session
        events
      end

      def recorded_artifacts(events, verify_blobs:)
        records = runtime.artifact_log.read(runtime.artifact_path, allow_empty: true)
        projection = validate_artifacts(records, events: events, verify_blobs: verify_blobs)
        statuses = projection.fetch("artifacts").to_h { |item| [item.fetch("artifact_id"), item.fetch("status")] }
        records.filter_map { |event| event.merge("status" => statuses.fetch(event.fetch("artifact_id"))) if event["e"] == "artifact" }
      end

      def validate_artifacts(artifact_events, events:, verify_blobs:)
        log = runtime.artifact_log
        return log.validate_sequence!(artifact_events, execution_events: events, artifact_path: runtime.artifact_path) if verify_blobs

        log.inspect_sequence!(artifact_events, execution_events: events, artifact_path: runtime.artifact_path)
      end

      def add_validated_projections(state, verify_blobs:)
        state["manifests"] = runtime.lease_read.load_attempt_manifests!(state.fetch("attempts"))
        state["outcome_context"] = runtime.run_outcomes.safe_outcome_context(state, verify_blobs: verify_blobs)
        state["outcome_coverage"] = runtime.run_outcomes.safe_outcome_coverage(state, verify_blobs: verify_blobs)
        state["failure_queue"] = project_failures(state)
        state
      end

      def project_failures(state)
        projection = runtime.failure_log.validate_file!(runtime.failure_path, execution_events: state.fetch("events"))
        runtime.failure_queue.project_failure_queue(state, failure_projection: projection)
      end

      def build_event_projection(events)
        EventProjection.new(events)
      end
    end
  end
end
