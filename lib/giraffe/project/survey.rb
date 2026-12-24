# frozen_string_literal: true

require_relative "../run_summary"

module Giraffe
  module Project
    # Reads where every launched issue of a project stands: still working, finished, or stopped until a person acts.
    # Reads recorded child run IDs only; it launches and writes nothing.
    class Survey
      FINISHED = %w[planned verified draft_pr delivered cancelled].freeze
      ACTIVE = %w[queued running].freeze

      def initialize(project) = @project = project

      def rows = @rows ||= issue_rows(project)
      def working? = rows.any? { |row| row["state"] == "working" }

      private

      attr_reader :project

      def issue_rows(parent)
        parent.state.fetch("children", {}).flat_map do |node, record|
          child = load(record["child_run_id"])
          child&.state&.fetch("kind", nil) == "milestone" ? issue_rows(child) : [row(parent, node: node, child: child)]
        end
      end

      def load(id)
        path = File.join(project.config["runs_dir"], id, "run.jsonl")
        Run.load(path) if File.file?(path)
      end

      def row(parent, node:, child:)
        return {"issue" => node, "state" => "stopped", "reason" => launch_error(parent, node: node)} unless child
        state = state_of(child)
        details = {"issue" => node, "run_id" => child.id, "path" => child.path, "state" => state, "status" => child.state["status"]}
        details.merge("pr_url" => RunSummary.new(child).pr_urls.first, "questions" => questions(child),
                      "reason" => (reason(child, parent: parent, node: node) if state == "stopped")).compact
      end

      def state_of(child)
        writing = writing?(child)
        status = child.reload!.state["status"]
        return "finished" if FINISHED.include?(status)
        ACTIVE.include?(status) && (writing || writing?(child)) ? "working" : "stopped"
      end

      # A writer saves its last status before it lets go of the lock, so an active status without a writer is a lost run.
      def writing?(child)
        path = File.join(child.directory, "harness.lock")
        return false unless File.exist?(path)
        File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) { |file| !file.flock(File::LOCK_SH | File::LOCK_NB) }
      end

      def questions(child)
        child.state.fetch("questions", []).map { |question| question.slice("id", "kind", "text") }.then { |list| list unless list.empty? }
      end

      def reason(child, parent:, node:)
        return "waiting for an answer" if child.state.fetch("questions", []).any?
        return launch_error(parent, node: node) if child.state["status"] == "queued"
        return "its process ended; resume the run" if child.state["status"] == "running"
        error = child.state["error"].to_s
        error.empty? ? "#{child.state['status']}; resume the run" : error
      end

      def launch_error(parent, node:)
        error = parent.state.fetch("child_launch_errors", {})[node].to_s
        error.empty? ? "its run did not start" : "its run did not start: #{error}"
      end
    end
  end
end
