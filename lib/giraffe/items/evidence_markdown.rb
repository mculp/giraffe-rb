# frozen_string_literal: true

module Giraffe
  module Items
    # Formats bounded, candidate-bound Markdown evidence summaries for Orca Item comments.
    class EvidenceMarkdown
      def initialize(run:, node:, question: nil)
        @run, @node, @question = run, node, question
      end

      def render(artifacts:, previews:, candidate_sha:, artifact_digest:)
        sections = [header_lines(candidate_sha: candidate_sha, artifact_digest: artifact_digest),
                    artifact_lines(artifacts), preview_lines(previews), attempt_lines, requirement_lines]
        lines = sections.flatten
        lines.empty? ? "No evidence recorded yet." : lines.join("\n")
      end

      private

      attr_reader :run, :node, :question

      def header_lines(candidate_sha:, artifact_digest:)
        rows = []
        rows << "- Candidate SHA: `#{candidate_sha}`" if candidate_sha
        rows << "- Diff summary: #{question['diff_summary']}" if question&.dig("diff_summary")
        rows << "- Artifact SHA-256: `#{artifact_digest}`" if artifact_digest
        rows + decision_lines
      end

      def decision_lines
        last = node["attempts"].last
        return [] unless last
        actor = last.fetch("actor", nil).then { |value| value.nil? ? "local" : value }
        rows = decided?(last) ? ["- Decision: #{last['result']} by #{actor}"] : []
        last["note"] ? rows + ["- Note: #{last['note']}"] : rows
      end

      def decided?(last) = !last["approved_at"].nil? || last["result"] == "ChangesRequested"

      def artifact_lines(artifacts)
        return [] if artifacts.empty?
        ["", "### Artifacts"] + artifacts.map { |item| format_artifact(item) }
      end

      def format_artifact(item)
        tag = item["stale"] ? "stale" : "current"
        sha = item["candidate_sha"] ? " sha=`#{item['candidate_sha'][0, 7]}`" : ""
        "- `#{item['family']}` (#{tag}, #{item['integrity']})#{sha} digest=`#{item['content_sha256'][0, 12]}`"
      end

      def preview_lines(previews)
        previews.flat_map { |preview| format_preview(preview) }
      end

      def format_preview(preview)
        content = preview.fetch("content")
        rows = check_lines(content) + clause_lines(content, statements: preview["clause_statements"].to_h)
        rows << "- Reason: #{content['reason']}" if content["reason"]
        rows
      end

      def check_lines(content)
        checks = Array(content["checks"])
        return [] if checks.empty?
        ["", "### Checks"] + checks.map { |row| "- `#{row['label']}`: exit #{row['exit_code']}" }
      end

      def clause_lines(content, statements:)
        clauses = Array(content.dig("ac_audit", "clauses"))
        return [] if clauses.empty?
        ["", "### Outcome Clauses"] + clauses.map { |row| format_clause(row, statements: statements) }
      end

      def format_clause(row, statements:)
        text = statements[row["clause_id"]]
        detail = text ? " — #{text}" : ""
        "- `#{row['clause_id']}`: #{row['verdict']}#{detail}"
      end

      def attempt_lines
        attempts = Array(node["attempts"])
        retries = Array(run["retries"]).select { |row| row["trigger"] == node["id"] }
        return [] if attempts.empty? && retries.empty?
        ["", "### Attempts & Repairs"] + attempts.map { |row| format_attempt(row) } + retries.map { |row| format_retry(row) }
      end

      def format_attempt(row)
        outcome = [row["result"], row["state"]].compact.first
        reason = row["reason"] ? " — #{row['reason']}" : ""
        "- Attempt ##{row['iteration']}: #{outcome}#{reason}"
      end

      def format_retry(row)
        "- Repair edge `#{row['loop']}` (attempt #{row['attempt']}): #{row['reason']}"
      end

      def requirement_lines
        reqs = Array(node.dig("attempts", -1, "requirements"))
        return [] if reqs.empty?
        ["", "### Requirements"] + reqs.map { |row| "- [#{row['status'] == 'met' ? 'x' : ' '}] #{row['requirement']}: #{row['reason']}" }
      end
    end
  end
end
