# frozen_string_literal: true

require_relative "progress"
require_relative "gate_view"
require_relative "node_repair"
require_relative "gate_review"
require_relative "gate_actions"
require_relative "tool_node"
require_relative "tool_store"
require_relative "../step_context"
require_relative "../attempt_provenance"
require_relative "../requirements"
require "time"

module Giraffe
  module Workflows
    # An added node has its own durable attempt in the harness checkpoint.
    # It has no lease to write a candidate or publish a PR.
    class Gate
      include GateReview

      attr_reader :run, :node, :progress, :record, :context

      def initialize(run:, services:, node:, progress:)
        @run, @services, @node, @progress = run, services, node, progress
        @record = attempt
        @context = StepContext.new(run: run, services: services, node: node["id"], attempt: record["attempt_id"])
      end

      def execute
        begin_attempt
        result = GateActions.for(node.fetch("kind")).call(self)
        run.check_cancelled!
        finish("completed", result: result) unless result == :repaired
      end

      # Records the gate's requirement as met unless the action already routed to repair.
      def explained
        result = yield
        explain(true, reason: result) unless result == :repaired
        result
      end

      def run_review = review
      def begin_model_attempt = services.model.begin_attempt(record["attempt_id"])

      def park_for_person(extra: {})
        id = "workflow-#{record['attempt_id']}"
        save(record.merge("status" => "waiting_for_answers", "approval_id" => id))
        run.update(status: "waiting_for_answers", questions: [question(id, extra: extra)], runtime: services.model.park_runtime)
        raise Parked, "A workflow decision is pending."
      end

      def update_record(updated) = (@record = updated)

      def note(result)
        @record = record.merge("evidence_sha256" => Contract.digest(result))
        result
      end

      def blocked!(blocked)
        @record = blocked.record
        explain(false, reason: blocked.message)
        finish("failed", result: blocked.message)
        NodeRepair.route?(run, context: context, node: node, blocked: blocked) ? :repaired : raise(Error, "#{node['name']} · #{blocked.message}")
      end

      def fail_gate(message)
        explain(false, reason: message)
        finish("failed", result: message)
        NodeRepair.route_loop?(run, context: context, node: node, failure: {record: record, message: message}) ? :repaired : raise(Error, "#{node['name']} · #{message}")
      end

      private

      attr_reader :services

      def begin_attempt
        check_candidate! if record["candidate_sha"]
        save(record)
        AttemptProvenance.record(run, node: node["id"], attempt: record["attempt_id"], settings: node)
      end

      def attempt
        previous = progress.current(node)
        raise Invalid, "Changes were requested for this candidate. Repair and re-verify before publishing." if previous&.dig("status") == "changes_requested"
        return previous if previous && previous["status"] != "failed"
        last = run.state.dig("runtime", "workflow_progress", node["id"])
        fresh(ToolStore.compact_history(last ? last.fetch("history", []) + [last.except("history")] : []))
      end

      def fresh(history)
        {"attempt_id" => SecureRandom.uuid, "iteration" => history.size + 1, "subject" => progress.subject(node),
         "started_at" => Time.now.utc.iso8601(6), "history" => history,
         "candidate_sha" => progress.commit(node), "status" => "active"}.compact
      end

      def check_candidate!
        context.git.clean!(context.worktree)
        return if context.git.head(context.worktree) == record["candidate_sha"]
        raise Invalid, "The worktree changed after the build."
      end

      def save(entry) = run.checkpoint_entry("workflow_progress", key: node["id"], value: entry)

      def finish(status, result:)
        save(record.merge("status" => status, "result" => result, "finished_at" => Time.now.utc.iso8601(6)))
      end

      def explain(met, reason:)
        context.record_requirements([Requirements.row("#{node['name']} #{node['kind']} completes with no blockers", met: met, reason: reason)])
      end

      def question(id, extra: {})
        {"id" => id, "kind" => node["kind"], "node_id" => node["id"], "role" => node["name"],
         "text" => node["prompt"], "attempt_id" => record["attempt_id"], "candidate_sha" => record["candidate_sha"]}.merge(extra).compact
      end
    end
  end
end
