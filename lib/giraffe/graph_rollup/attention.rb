# frozen_string_literal: true

module Giraffe
  class GraphRollup
    # Derives needs-attention items and summary lines for a run and its descendants.
    class Attention
      WORDS = {"approval" => ["needs approval", "need approval"],
               "question" => ["has unanswered questions", "have unanswered questions"],
               "parked" => ["is parked", "are parked"], "failed" => ["has failed", "have failed"]}.freeze

      def self.own(run, snapshot:, path:) = new(run: run, snapshot: snapshot, path: path).own

      def self.summarize(items)
        groups = items.group_by { |e| e["kind"] }.transform_values { |rows| rows.map { |e| e["run_id"] }.uniq.size }
        summary = groups.map { |kind, runs| "#{runs} #{runs == 1 ? 'issue' : 'issues'} #{WORDS.fetch(kind)[runs == 1 ? 0 : 1]}" }
        {"count" => items.sum { |e| e["count"] }, "summary" => summary, "items" => items}
      end

      def self.entry(kind, reason:, target:, run:)
        {"kind" => kind, "count" => 1, "reason" => reason, "run_id" => run.id,
         "ticket" => run.state.dig("ticket", "id"), "target" => target}
      end

      def initialize(run:, snapshot:, path:)
        @run, @snapshot, @path = run, snapshot, path
      end

      def own = approval_items + question_items + stop_items

      private

      attr_reader :run, :snapshot, :path

      def approval_items
        Array(snapshot["nodes"]).filter_map { |node| approval_item(node) }
      end

      def approval_item(node)
        return unless node["kind"] == "approval" && node["status"] == "waiting_for_answers"
        candidate = snapshot["candidate_sha"]
        reason = "waiting for approval of #{candidate ? "candidate #{candidate[0, 12]}" : 'the verified candidate'}"
        self.class.entry("approval", reason: reason, target: target(node["id"]), run: run)
      end

      def question_items
        open = Array(snapshot["questions"]).reject { |q| q["kind"] == "approval" }
        return [] if open.empty?
        noun = open.size == 1 ? "question" : "questions"
        [self.class.entry("question", reason: "#{open.size} unanswered #{noun}: #{open.first['text']}",
                          target: target(waiting_node), run: run).merge("count" => open.size)]
      end

      def stop_items
        stopped = stop_kind
        return [] unless stopped
        reason = snapshot["error"].to_s.empty? ? "run is #{stopped}" : snapshot["error"].to_s
        [self.class.entry(stopped, reason: reason, target: target(nil), run: run)]
      end

      def stop_kind
        return "failed" if run.state["status"] == "failed" || terminal_node_failure?
        return "parked" if run.state["status"] == "paused" && !snapshot["error"].to_s.empty?
        nil
      end

      def terminal_node_failure?
        snapshot["terminal"] && Array(snapshot["nodes"]).any? { |n| n["run_state"] == "failed" && n["blocked_reasons"].to_a.any? }
      end

      def waiting_node = Array(snapshot["nodes"]).find { |n| n["status"] == "waiting_for_answers" }&.fetch("id", nil)
      def target(node_id) = {"run_ids" => path.dup, "node_id" => node_id}
    end
  end
end
