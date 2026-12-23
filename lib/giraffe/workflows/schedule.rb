# frozen_string_literal: true

require_relative "gate"
require_relative "conditions"

module Giraffe
  module Workflows
    class Schedule
      attr_reader :stages

      def initialize(run:, services:)
        @run, @services = run, services
        @stages = plan ? Contract.stages(plan["finish"]) : Contract.stages("PUBLISH")
        raise Invalid, "The pinned workflow requires a different engine." if plan && !Contract.compatible?(plan)
      end

      def options(node) = plan&.dig("settings", node).then { |opts| opts.is_a?(Hash) ? opts : {} }

      # A shorter workflow ends only when the normal coordinator admits
      # the next stage. A failed VERIFY must still return to BUILD.
      def finished?(projection)
        return delivered? if stages.last == "DONE"
        return published?(projection) if stages.last == "PUBLISH"
        successor = Contract::STAGES[stages.size]
        projection["runnable"].include?(successor) && projection["open_attempts"].empty?
      end

      def finish = run.update(status: Contract::GOALS.fetch(stages.last))

      def next_attempt(projection)
        return nil if NodeRepair.recover!(run, worktree: File.join(run.directory, "worktree"))
        projection["open_attempts"].find { |row| stages.include?(row["node"]) } || start_next(projection)
      end

      def refresh_delivery(gate)
        coordinator = run.coordinator
        attempt = coordinator.resume(offline: true).fetch("open_attempts").find { |row| row["node"] == "DONE" }
        coordinator.defer_delivery("DONE", attempt_id: attempt.fetch("attempt_id"), gate: gate) if attempt
        return if prepare(gate)
        coordinator.start(gate, worktree: File.join(run.directory, "worktree"), refresh: true)
      end

      # Whether a resume opened BOT-FEEDBACK again, in place of the BUILD its findings had queued.
      def feedback_rechecked?(projection) = feedback_recheck.call(projection)

      # Runs a red delivery gate again on the same candidate, in place of the repair it queued.
      def recheck_delivery(gate, note:)
        attempt = run.coordinator.start(gate, worktree: File.join(run.directory, "worktree"), refresh: true).fetch("attempt_id")
        run.coordinator.partial(gate, attempt_id: attempt, note: note)
      end

      private

      attr_reader :run, :services

      def feedback_recheck
        @feedback_recheck ||= Steps::BotFeedback::ResumeRecheck.new(run: run, services: services, schedule: self)
      end

      # A draft alone never completes the delivery graph; DONE itself must have completed.
      def delivered? = run.coordinator.snapshot.fetch("terminal")

      # The event alone is insufficient after an interruption. Finalization
      # requires the same closed attempt and candidate that a reader sees.
      def published?(projection)
        return false if projection.dig("external", "pr", "state") == "not_published"
        return true if run.coordinator.recorded_view["publication"]
        raise Invalid, "Publish has no matching draft record for this commit"
      end

      def plan = run.workflow

      def start_next(projection)
        record_declared_skips
        node = stages.find { |name| projection["runnable"].include?(name) && !skipped?(name) }
        raise Error, "no supported runnable step; inspect coordinator status" unless node
        return if prepare(node)
        admit(node)
      end

      def admit(node)
        protected = run.coordinator.policy.dig("nodes", node, "mutation_guard")
        run.coordinator.start(node, worktree: protected ? File.join(run.directory, "worktree") : nil)
      rescue PrGraph::Coordinator::CoordinatorError
        return if prepare(node)
        raise
      end

      # A conditional gate whose prerequisite is unmet is not started, so the coordinator never sees an attempt for it.
      # The skip, with its rule and reason, is kept in the run's skipped_steps for the candidate it was decided for.
      def skipped?(node)
        reason = Conditions.new(run: run, services: services).skip_reason(node)
        return false unless reason
        raise Invalid, "Skipping #{node} needs a reason." if reason["reason"].to_s.strip.empty?
        record_skip(node, reason: reason)
      end

      def record_skip(node, reason:)
        row = reason.merge("candidate_sha" => candidate_for(node))
        run.checkpoint_entry("skipped_steps", key: node, value: row) unless run.state.dig("runtime", "skipped_steps", node) == row
        true
      end

      # Records optional stages declared as skipped in the pinned workflow once their upstream work is ready.
      def record_declared_skips
        Array(plan&.dig("skips")).each do |entry|
          node = entry["node"]
          next unless stages.include?(node) && ready_to_record_skip?(node)
          record_skip(node, reason: {"rule" => "template_skip", "reason" => entry["reason"]})
        end
      end

      def ready_to_record_skip?(node)
        return false unless Contract::OPTIONAL_STAGES.include?(node)
        before_build = Contract::STAGES.index(node) < Contract::STAGES.index("BUILD")
        before_build ? true : !candidate_for(node).nil?
      end

      # Stages before BUILD are skipped before any candidate exists; their skip is not tied to one.
      def candidate_for(node)
        return nil if Contract::STAGES.index(node).to_i < Contract::STAGES.index("BUILD")
        StepContext.new(run: run, services: services, node: node, attempt: nil).artifact_record("build_manifest").fetch("candidate_sha")
      rescue Error
        nil
      end

      def prepare(stage)
        run.reload!
        return unless plan && !plan["nodes"].empty?
        progress = Progress.new(state: run.state, graph: run.coordinator.snapshot)
        gate = progress.pending(stage)
        perform(gate, progress: progress) if gate
      end

      def perform(node, progress:)
        Gate.new(run: run, services: services, node: node, progress: progress).execute
        run.sync
        true
      end
    end
  end
end
