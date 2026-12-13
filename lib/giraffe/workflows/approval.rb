# frozen_string_literal: true

require_relative "progress"
require_relative "../git"

module Giraffe
  module Workflows
    class Approval
      def initialize(run, id)
        @run, @id, @git = run, id, Git.new
      end

      def accept!
        question = @run.state["questions"].find { |q| q["kind"] == "approval" && q["id"] == @id }
        raise Error, "no open question for this approval" unless question
        progress = Progress.new(@run.state, @run.coordinator.snapshot)
        node = @run.workflow["nodes"].find { |row| row["id"] == question["node_id"] }
        accept_current!(node, progress)
      end

      private

      def accept_current!(node, progress)
        record = progress.current(node) if node && node["kind"] == "approval"
        raise Error, "stale revision for this approval" unless record && record["status"] == "waiting_for_answers" && record["approval_id"] == @id
        verify_head!(record["candidate_sha"]) if record["candidate_sha"]
        record_decision(node, record)
      end

      def verify_head!(sha)
        raise Invalid, "Restore the exact clean candidate before approving this step." unless clean_head == sha
      end

      def clean_head
        worktree = File.join(@run.directory, "worktree")
        @git.clean!(worktree)
        @git.head(worktree)
      rescue Error, SystemCallError
        nil
      end

      def record_decision(node, record)
        now = Time.now.utc.iso8601(6)
        decision = record.merge("status" => "completed", "result" => "Approved", "approved_at" => now, "finished_at" => now)
        runtime = @run.state["runtime"]
        results = runtime.fetch("workflow_progress").merge(node["id"] => decision)
        @run.update(runtime: runtime.merge("workflow_progress" => results), questions: [], status: "paused")
      end
    end
  end
end
