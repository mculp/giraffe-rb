# frozen_string_literal: true

require_relative "progress"
require_relative "gate_view"
require_relative "gate_repair"
require_relative "tool_node"
require_relative "tool_store"
require_relative "../step_context"
require "time"

module Giraffe
  module Workflows
    # An added node has its own durable attempt in the harness checkpoint.
    # It has no lease to write a candidate or publish a PR.
    class Gate
      def initialize(run, services, node, progress)
        @run, @services, @node, @progress = run, services, node, progress
        @record = attempt
        @context = StepContext.new(run, services, node["id"], @record["attempt_id"])
      end

      def execute
        check_candidate! if @record["candidate_sha"]
        save(@record)
        result = perform
        @run.check_cancelled!
        finish("completed", result) unless result == :repaired
      end

      private

      def attempt
        previous = @progress.current(@node)
        raise Invalid, "Changes were requested for this candidate. Repair and re-verify before publishing." if previous&.dig("status") == "changes_requested"
        return previous if previous && previous["status"] != "failed"
        last = @run.state.dig("runtime", "workflow_progress", @node["id"])
        fresh(ToolStore.compact_history(last ? last.fetch("history", []) + [last.except("history")] : []))
      end

      def fresh(history)
        {"attempt_id" => SecureRandom.uuid, "iteration" => history.size + 1, "subject" => @progress.subject(@node),
         "started_at" => Time.now.utc.iso8601(6), "history" => history,
         "candidate_sha" => @progress.commit(@node), "status" => "active"}.compact
      end

      def check_candidate!
        @context.git.clean!(@context.worktree)
        return if @context.git.head(@context.worktree) == @record["candidate_sha"]
        raise Invalid, "The worktree changed after the build."
      end

      def save(record) = @run.checkpoint_entry("workflow_progress", @node["id"], record)

      def finish(status, result)
        save(@record.merge("status" => status, "result" => result, "finished_at" => Time.now.utc.iso8601(6)))
      end

      def perform
        kind = @node.fetch("kind")
        return wait_for_person if %w[approval question].include?(kind)
        return send(kind) if %w[check review tool custom].include?(kind)
        raise Invalid, "Unknown workflow node."
      end

      def wait_for_person
        id = "workflow-#{@record['attempt_id']}"
        return "Answered" if @node["kind"] == "question" && @run.state["answers"].key?(id)
        save(@record.merge("status" => "waiting_for_answers", "approval_id" => id))
        @run.update(status: "waiting_for_answers", questions: [question(id)])
        raise Parked, "A workflow decision is pending."
      end

      def question(id)
        {"id" => id, "kind" => @node["kind"], "node_id" => @node["id"], "role" => @node["name"],
         "text" => @node["prompt"], "attempt_id" => @record["attempt_id"], "candidate_sha" => @record["candidate_sha"]}
          .merge(@node["kind"] == "approval" ? GateView.new(@context, @record).to_h : {}).compact
      end

      def check
        command = Contract.checks(@run.config).fetch(@node["check"])
        result = @context.read_only_checks([command]).first
        code = note(result).fetch("exit_code")
        fail_gate("Check exited with status #{code}") unless code.zero?
        "Check passed"
      end

      # The node runs in ToolNode; a block keeps the record it reached so its evidence is saved with the failure.
      def tool
        ToolNode.new(@run, @node, @progress, @context).call(@record).then { |summary, rec| (@record = rec) && summary }
      rescue ToolBlocked => blocked
        @record = blocked.record
        finish("failed", blocked.message)
        GateRepair.route?(@run, @context, @node, blocked) ? :repaired : raise(Error, "#{@node['name']} · #{blocked.message}")
      end

      def custom
        result = @context.ask("custom", {"step" => @node["name"], "instruction" => @node["prompt"]}, unit: @node["id"])
        note(result)
        result["summary"].to_s.strip.empty? ? "Custom step completed" : result["summary"]
      end

      def review
        @services.model.begin_attempt(@record["attempt_id"], @node)
        result = @context.ask("review", review_inputs, unit: @node["id"])
        blockers = note(result)["findings"].select { |item| item["severity"] == "blocking" }
        fail_gate(review_failure(blockers)) unless blockers.empty?
        "No blocking findings"
      end

      # The operator sees where to start, without publishing review prose,
      # absolute paths or names that are absent from this candidate's diff.
      def review_failure(blockers)
        summary = blockers.one? ? "1 blocking finding" : "#{blockers.size} blocking findings"
        files = blockers.map { |item| item.fetch("file") } & changed_paths
        files.empty? ? summary : "#{summary} in #{files.first(3).join(', ')}"
      end

      def changed_paths
        names = @context.git.call(@context.worktree, "diff", "--name-only", "-z", "#{@context.base_sha}...HEAD", "--")
        names.split("\0").select { |name| name.match?(/\A[\p{L}\p{N}._\/ -]{1,100}\z/) && !PrGraph::ContentScan.violation(name, name) }
      end

      def review_inputs
        {"plan" => @context.artifact("implementation_plan"), "diff" => @context.git.diff(@context.worktree, @context.base_sha),
         "checks" => @context.artifact("build_manifest")["checks"], "candidate_sha" => @record["candidate_sha"]}
      end

      def fail_gate(message)
        finish("failed", message)
        raise Error, "#{@node['name']} · #{message}"
      end

      def note(result)
        @record = @record.merge("evidence_sha256" => Contract.digest(result))
        result
      end
    end
  end
end
