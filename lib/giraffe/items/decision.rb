# frozen_string_literal: true

module Giraffe
  module Items
    # Builds Orca Needs-you decision payloads bound to exact Giraffe revision, candidate SHA, and verification digest.
    class Decision
      ASK_LIMIT = 140

      def initialize(run:)
        @run = run
      end

      def for(node, status:, question: nil)
        return nil unless status.status == "needs-you"
        return question_decision(node, question: question) if question
        return interruption_decision(node) if node["id"] == "BUILD" && run["build_interruption"]
        fallback_decision(node)
      end

      private

      attr_reader :run

      def question_decision(node, question:)
        return approval_decision(node, question: question) if question["kind"] == "approval"
        kind = question["kind"] == "recurrence_stop" ? "recurrence_stop" : "question"
        {"question_id" => question.fetch("id"), "kind" => kind, "ask" => format_ask(question["text"]),
         "options" => [], "recommended" => nil, "binding" => binding_for(node, question: question)}
      end

      def approval_decision(node, question:)
        short = candidate_for(node, question: question).to_s[0, 7]
        target = node.fetch("before", nil).then { |value| value.nil? ? "next step" : value }
        {"question_id" => question.fetch("id"), "kind" => "approval", "ask" => approval_ask(question, short: short, target: target),
         "options" => approval_options(short: short, target: target), "recommended" => 1, "binding" => binding_for(node, question: question)}
      end

      def approval_ask(question, short:, target:)
        diff = question["diff_summary"]
        body = diff ? "Approve candidate #{short} (#{diff}) for #{target}?" : "Approve candidate #{short} for #{target}?"
        format_ask(body)
      end

      def approval_options(short:, target:)
        [{"id" => "approve", "label" => "Approve candidate #{short}", "detail" => "Verify SHA #{short} and advance to #{target}"},
         {"id" => "request_changes", "label" => "Request changes", "detail" => "Block #{target} and return to BUILD for revision"}]
      end

      def interruption_decision(node)
        options = [{"id" => "keep_edits", "label" => "Keep edits and resume", "detail" => "Resume BUILD keeping existing worktree changes"},
                   {"id" => "discard_edits", "label" => "Discard edits and resume", "detail" => "Reset dirty worktree files and resume BUILD"}]
        options << {"id" => "extra_turns", "label" => "Grant extra turns", "detail" => "Increase turn limit and resume BUILD"} if run.dig("build_interruption", "has_max_turns")
        {"question_id" => nil, "kind" => "build_interruption", "ask" => format_ask("BUILD stopped mid-unit; how should it resume?"),
         "options" => options, "recommended" => 1, "binding" => binding_for(node, question: nil)}
      end

      def fallback_decision(node)
        label = [node["name"], node["id"]].compact.first
        reason = node["status"] == "changes_requested" ? "Changes were requested on #{label}" : fallback_reason(node)
        {"question_id" => nil, "kind" => "question", "ask" => format_ask("#{reason}; how should this run proceed?"),
         "options" => [], "recommended" => nil, "binding" => binding_for(node, question: nil)}
      end

      def fallback_reason(node)
        [run["error"], node["reason"], "#{node['id']} stopped"].compact.first
      end

      def candidate_for(node, question:)
        [question&.dig("candidate_sha"), node["candidate_sha"], run["candidate_sha"]].compact.first
      end

      def binding_for(node, question:)
        {"run_id" => run.fetch("run_id"), "node_id" => node.fetch("id"), "question_id" => question&.dig("id"),
         "revision" => run.fetch("revision"), "candidate_sha" => candidate_for(node, question: question),
         "verification_sha256" => question&.dig("verification_sha256")}
      end

      def format_ask(text)
        clean = text.to_s.gsub(/\s+/, " ").strip
        clean = "How should this Giraffe step proceed?" if clean.empty?
        trimmed = clean.sub(/[?.!]+\z/, "")
        clipped = trimmed.length < ASK_LIMIT ? trimmed : "#{trimmed[0, ASK_LIMIT - 2]}…"
        "#{clipped}?"
      end
    end
  end
end
