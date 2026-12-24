# frozen_string_literal: true

require_relative "node_attempt"
require_relative "progress"
require_relative "../git"

module Giraffe
  module Workflows
    # Only these explicit actions decide a human gate. An answer, comment, model
    # output, resume or retry never reaches this class. A decision is bound to
    # the gate's subject (plan, prerequisites and candidate), so a changed
    # candidate or verification leaves an older decision unused.
    class Approval
      DEFAULT_ACTOR = "local"
      REFUSED = "Changes requested"

      def initialize(run, id:, actor: nil, request_id: nil)
        @run, @id, @git = run, id, Git.new
        @actor = actor.to_s.empty? ? DEFAULT_ACTOR : actor.to_s
        @request_id = request_id
      end

      def accept!
        decide!("Approved", check_head: true)
      end

      # Records the refusal and keeps PUBLISH blocked. The run stays paused;
      # a later resume or repair has to earn a fresh VERIFY and approval.
      def request_changes!(note = nil)
        decide!("ChangesRequested", check_head: false, note: note)
      end

      private

      attr_reader :run, :id, :git, :actor, :request_id

      def decide!(result, check_head:, note: nil)
        node, progress = questioned_node!, Progress.new(state: run.state, graph: run.coordinator.snapshot)
        record = current_record!(node, progress: progress)
        verify_head!(record["candidate_sha"]) if check_head && record["candidate_sha"]
        record_decision(node, record: record, result: result, note: note)
        close_attempt(node, progress: progress, record: record)
      end

      # If the run stops before this, a resume closes an approved attempt and the next BUILD retires a refused one.
      def close_attempt(node, progress:, record:)
        refused = run.state.dig("runtime", "workflow_progress", node["id"], "status") == "changes_requested"
        NodeAttempt.new(run: run, node: node, progress: progress, record: record).close(reason: (REFUSED if refused))
      end

      def questioned_node!
        question = open_question!
        run.workflow["nodes"].find { |row| row["id"] == question["node_id"] }
      end

      def open_question!
        run.state["questions"].find { |q| q["kind"] == "approval" && q["id"] == id } ||
          raise(Error, "no open question for this approval")
      end

      # current() only returns a record whose subject still matches, so an
      # approval for an older candidate or verification is never found here.
      def current_record!(node, progress:)
        record = progress.current(node) if node && node["kind"] == "approval"
        raise Error, "stale revision for this approval" unless record && record["status"] == "waiting_for_answers" && record["approval_id"] == id
        record
      end

      def verify_head!(sha)
        raise Invalid, "Restore the exact clean candidate before approving this step." unless clean_head == sha
      end

      def clean_head
        worktree = File.join(run.directory, "worktree")
        git.clean!(worktree)
        git.head(worktree)
      rescue Error, SystemCallError
        nil
      end

      def record_decision(node, record:, result:, note:)
        runtime = run.state["runtime"]
        results = runtime.fetch("workflow_progress").merge(node["id"] => decision(record, result: result, note: note))
        run.update(runtime: runtime.merge("workflow_progress" => results), questions: [], status: "paused")
      end

      def decision(record, result:, note:)
        now = Time.now.utc.iso8601(6)
        approved = result == "Approved"
        base = record.merge("status" => approved ? "completed" : "changes_requested", "result" => result, "actor" => actor,
                            "request_id" => request_id, "note" => note.to_s.strip.empty? ? nil : note.to_s.strip, "finished_at" => now)
        (approved ? base.merge("approved_at" => now) : base).compact
      end
    end
  end
end
