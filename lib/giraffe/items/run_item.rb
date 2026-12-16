# frozen_string_literal: true

module Giraffe
  module Items
    # Builds the run-level parent Orca Item and derives available actions for the projected snapshot.
    class RunItem
      NOTE_LIMIT = 200
      DONE_STATUSES = %w[planned verified draft_pr delivered].freeze

      def initialize(run:, items:, actions: nil)
        @run, @items, @actions = run, items, actions
      end

      def to_h
        status, note = run_status_and_note
        {"external_key" => "giraffe:#{run.fetch('run_id')}:run", "title" => title, "done_means" => done_means,
         "owner" => "giraffe:engine", "status" => status, "status_note" => note, "summary_markdown" => summary_markdown}
      end

      def available_actions
        raw = actions ? actions.dup : inferred_actions
        expand_approval(raw)
      end

      private

      attr_reader :run, :items, :actions

      def title
        ticket = run.fetch("ticket")
        "Giraffe run #{ticket.fetch('id')}: #{ticket.fetch('title')}"
      end

      def done_means
        finish = run.dig("workflow", "finish")
        target = finish.nil? ? "PUBLISH" : finish
        "Complete workflow through #{target} with verified candidate-bound evidence."
      end

      def run_status_and_note
        return ["canceled", nil] if run["status"] == "cancelled" || run["cancel_requested"] == true
        return ["done", nil] if run["terminal"] == true || DONE_STATUSES.include?(run["status"])
        return ["needs-you", nil] if needs_you?
        return ["in-progress", nil] if items.any? { |item| item["status"] == "in-progress" }
        ["waiting", clip_note(waiting_note)]
      end

      def needs_you?
        run["status"] == "waiting_for_answers" || items.any? { |item| item["status"] == "needs-you" }
      end

      def waiting_note
        first = items.find { |item| item["status"] == "waiting" }
        return first["status_note"] if first && first["status_note"]
        run["status"] == "paused" ? "Run paused; ready to resume" : "Waiting on scheduled step"
      end

      def summary_markdown
        done = items.count { |item| item["status"] == "done" }
        lines = ["- Run status: `#{run['status']}` (revision #{run['revision']})", "- Progress: #{done}/#{items.size} nodes done"]
        lines << "- Candidate SHA: `#{run['candidate_sha']}`" if run["candidate_sha"]
        lines << "- Error: #{run['error']}" if run["error"]
        lines.join("\n")
      end

      def inferred_actions
        return [] if run.dig("inspection", "read_only") || run["terminal"] || DONE_STATUSES.include?(run["status"]) || run["cancel_requested"]
        questions = Array(run["questions"])
        interaction = questions.empty? ? "resume" : (questions.first["kind"] == "approval" ? "approve" : "answer")
        ["cancel", interaction]
      end

      def expand_approval(list)
        return list unless list.include?("approve")
        (list | ["request_changes"]).sort_by { |name| %w[approve request_changes answer resume promote sync cancel].index(name) || 99 }
      end

      def clip_note(text)
        clean = text.to_s.gsub(/\s+/, " ").strip
        clean.length <= NOTE_LIMIT ? clean : "#{clean[0, NOTE_LIMIT - 1]}…"
      end
    end
  end
end
