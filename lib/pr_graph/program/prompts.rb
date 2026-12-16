# frozen_string_literal: true

require "shellwords"

module PrGraph
  module Programs
    class Prompts
      CHILD = <<~PROMPT
        /pr-graph %{ticket}

        Program child of `%{program}`. Run autonomously to the DONE GATE; do not stop to ask questions.
        - Branch `%{branch}`, topology %{topology}.
        - Use TEST_ENV_NUMBER=%{env} for every spec run in this worktree.
        - Project context: read `%{context}` before INVESTIGATE. The codebase and prior-art lanes
          start from it and search only what it does not answer.
      PROMPT

      REBASE = <<~PROMPT
        /pr-graph adopt %{branch} (PR #%{pr})

        Program child of `%{program}`: %{reason}. Rebase before anything else with
        `git rebase --onto %{onto} %{old_base}`%{retarget}, resolve conflicts in BUILD, then run to the
        DONE GATE autonomously. Use TEST_ENV_NUMBER=%{env}.
      PROMPT

      REOPEN = <<~PROMPT
        /pr-graph adopt %{target}

        Program child of `%{program}`, reopened: %{reason}
        Fix what this names in BUILD, re-run VERIFY, push, and run to the DONE GATE autonomously.
        Use TEST_ENV_NUMBER=%{env}.
      PROMPT

      # The approved launch names the durable channel where the supervisor records decisions.
      QUESTION = <<~NOTE
        - Never ask a question in this chat; no one reads it. When you need a question, decision, blocker, or
          permission answered, record it with the options and your recommendation:
          `ruby "$PR_GRAPH_SCRIPTS/program.rb" ask %{program} %{ticket} "<question>"`
          Then run `ruby "$PR_GRAPH_SCRIPTS/program.rb" await %{program} <question-id>` as a background shell
          and keep moving any work that does not depend on the answer. When it exits 0, its output is the
          answer, recorded by the program's supervisor or the user who launched this program, and it carries
          that user's authority for this run. When it exits 3, or the shell is killed, the question is still
          open: run the same await again. Never idle without an await running for an open question.
      NOTE

      def initialize(plan) = @plan = plan

      def child(ticket, base:, parent:)
        text = format(CHILD, ticket: ticket["id"], program: plan["program_id"], branch: ticket["branch"],
                      topology: topology(base, parent: parent), env: env_number(ticket), context: plan["context"])
        text + question_note(ticket)
      end

      def rebase(ticket, status:, change:)
        onto = change.base.ref
        old_base = status.fetch("base_sha", nil) || status["base_ref"]
        format(REBASE, branch: ticket["branch"], pr: status["pr"], program: plan["program_id"], reason: change.reason,
               onto: onto, old_base: old_base, retarget: retarget_note(onto, old_base: old_base), env: env_number(ticket)) + question_note(ticket)
      end

      def reopen(ticket, status:, reason:)
        target = status["pr"] ? "#{ticket['branch']} (PR ##{status['pr']})" : ticket["branch"]
        format(REOPEN, target: target, program: plan["program_id"], reason: reason, env: env_number(ticket)) + question_note(ticket)
      end

      private

      attr_reader :plan

      def topology(base, parent:)
        return "new, off `#{base.ref}`" unless parent
        "stacked on #{parent}'s branch `#{base.ref}` at #{base.sha}; " \
          "open the PR against `#{base.ref.delete_prefix('origin/')}`"
      end

      def retarget_note(onto, old_base:)
        return "" unless onto == "origin/#{plan['base']}" && old_base != onto
        " and change the PR base to `#{plan['base']}`"
      end

      def question_note(ticket) = format(QUESTION, program: Shellwords.escape(plan["program_id"]), ticket: ticket["id"])
      def env_number(ticket) = plan["env_offset"] + plan.fetch("tickets").index(ticket) + 1
    end
  end
end
