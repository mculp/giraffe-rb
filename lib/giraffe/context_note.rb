# frozen_string_literal: true

require "digest"
require_relative "github_failures"
require_relative "steps/post_publication"
require_relative "context_writers"
require_relative "workflows/skipped_inputs"
require_relative "context_note/document"

module Giraffe
  # Keeps what a run learned about the implementation: one note for each pull request, in the store the repository's
  # context_writer names. A later candidate with another diff updates that note.
  class ContextNote < Steps::PostPublication
    include GithubFailures

    # last is what the previous note of this run returned. The same diff keeps it, with no model call and no write.
    def write(context, last: nil)
      on_github { confirm(context) }
      diff = context.git.diff(worktree, base: context.base_sha)
      sha = Digest::SHA256.hexdigest(diff)
      record = last && last["diff_sha256"] == sha ? last : written(diff, diff_sha256: sha)
      record.merge("candidate_sha" => candidate)
    end

    REFUSED = "Write the note from what you were given; leave questions empty."
    private_constant :REFUSED

    private

    def written(diff, diff_sha256:)
      document = Document.new(ask(diff), ticket: context.run.state.fetch("ticket"), publication: published)
      {"title" => document.title, "diff_sha256" => diff_sha256, "written" => send_note(document, diff_sha256: diff_sha256)}
    end

    def ask(diff)
      plan = Workflows::SkippedInputs.artifact(context, family: "implementation_plan", stage: "PLAN")
      tests = Workflows::SkippedInputs.artifact(context, family: "test_plan", stage: "PLAN")
      context.ask("context_note", inputs: {"diff" => diff, "plan" => plan, "test_plan" => tests}.compact, refuse_questions: REFUSED) { |output| output }
    end

    def send_note(document, diff_sha256:)
      once(effect_key("context_note", candidate, diff_sha256), intent: {"effect" => "context_note"}) do
        ContextWriters.for(context.run.config, cwd: worktree).write(document.note)
      end
    end
  end
end
