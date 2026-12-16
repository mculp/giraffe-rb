# frozen_string_literal: true

require_relative "progress"
require_relative "gate_view"
require_relative "node_repair"
require_relative "gate_review"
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

      def initialize(run:, services:, node:, progress:)
        @run, @services, @node, @progress = run, services, node, progress
        @record = attempt
        @context = StepContext.new(run: run, services: services, node: node["id"], attempt: record["attempt_id"])
      end

      def execute
        begin_attempt
        result = perform
        run.check_cancelled!
        finish("completed", result: result) unless result == :repaired
      end

      private

      attr_reader :run, :services, :node, :progress, :record, :context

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

      def perform
        kind = node.fetch("kind")
        return wait_for_person if %w[approval question].include?(kind)
        return explained(kind) if %w[check review tool].include?(kind)
        raise Invalid, "Unknown workflow node."
      end

      # A gate passes only with its requirement met; every block keeps the unmet requirement and its reason.
      def explained(kind)
        result = send(kind)
        explain(true, reason: result) unless result == :repaired
        result
      end

      def explain(met, reason:)
        context.record_requirements([Requirements.row("#{node['name']} #{node['kind']} completes with no blockers", met: met, reason: reason)])
      end

      def wait_for_person
        id = "workflow-#{record['attempt_id']}"
        return "Answered" if node["kind"] == "question" && run.state["answers"].key?(id)
        save(record.merge("status" => "waiting_for_answers", "approval_id" => id))
        run.update(status: "waiting_for_answers", questions: [question(id)])
        raise Parked, "A workflow decision is pending."
      end

      def question(id)
        {"id" => id, "kind" => node["kind"], "node_id" => node["id"], "role" => node["name"],
         "text" => node["prompt"], "attempt_id" => record["attempt_id"], "candidate_sha" => record["candidate_sha"]}
          .merge(node["kind"] == "approval" ? GateView.new(context: context, record: record).to_h : {}).compact
      end

      def check
        command = Contract.checks(run.config).fetch(node["check"])
        result = context.read_only_checks([command]).first
        code = note(result).fetch("exit_code")
        return fail_gate("Check exited with status #{code}") unless code.zero?
        "Check passed"
      end

      # The node runs in ToolNode; a block keeps the record it reached so its evidence is saved with the failure.
      def tool
        ToolNode.new(run: run, node: node, progress: progress, context: context).call(record).then { |summary, rec| (@record = rec) && summary }
      rescue ToolBlocked => blocked
        blocked!(blocked)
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

      def note(result)
        @record = record.merge("evidence_sha256" => Contract.digest(result))
        result
      end
    end
  end
end
