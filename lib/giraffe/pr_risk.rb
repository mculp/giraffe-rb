# frozen_string_literal: true

require "digest"
require_relative "github_failures"
require_relative "steps/post_publication"
require_relative "workflows/skipped_inputs"
require_relative "pr_risk/report"

module Giraffe
  # Tells the reviewer how risky the pull request is and where to look first: one comment and one pr-risk label, both
  # replaced when the diff changes. It is advice. It never sends work back to BUILD.
  class PrRisk < Steps::PostPublication
    include GithubFailures

    # last is what the previous assessment of this run returned. The same diff keeps it, with no model call and nothing
    # sent to GitHub.
    def assess(context, last: nil)
      on_github { confirm(context) }
      diff = context.git.diff(worktree, base: context.base_sha)
      sha = Digest::SHA256.hexdigest(diff)
      record = last && last["diff_sha256"] == sha ? last : assessed(diff, diff_sha256: sha)
      record.merge("candidate_sha" => candidate)
    end

    REFUSED = "Assess the pull request from what you were given; leave questions empty."
    private_constant :REFUSED

    private

    def assessed(diff, diff_sha256:)
      report = Report.new(ask(diff))
      report.record.merge("diff_sha256" => diff_sha256, "note" => post(report, diff_sha256: diff_sha256))
    end

    def ask(diff)
      verification = Workflows::SkippedInputs.artifact(context, family: "verification", stage: "VERIFY")
      context.ask("risk", inputs: {"diff" => diff, "verification" => verification}.compact, refuse_questions: REFUSED) { |output| output }
    end

    # Keyed by the candidate as well as the diff, so that a diff the run comes back to replaces the note again.
    def post(report, diff_sha256:)
      once(effect_key("risk", candidate, diff_sha256), intent: {"effect" => "risk", "level" => report.level}) do
        on_github { note(report) }
      end
    end

    def note(report)
      context.github.risk_note.post(repo: repo, pr_number: pr_number, candidate_sha: candidate, level: report.level, body: report.text(candidate))
    end
  end
end
