# frozen_string_literal: true

module PublishGateFixture
  PR_BODY = "## Description\nChanges report.\n\n## Notes\nExecutable checks passed."

  class FakeGitHub
    def publish(**args)
      sha = Giraffe::Git.new.head(args.fetch(:worktree))
      {"schema_version" => 1, "action" => "created", "observed_at" => TIME,
       "repository" => {"id" => "repo-1", "name_with_owner" => "example/app"},
       "pull_request" => pull_request(args, sha: sha)}
    end

    TIME = "2026-10-31T12:00:00Z"

    private

    def pull_request(args, sha: sha)
      {"id" => "pr-1", "number" => 12, "url" => "https://github.com/example/app/pull/12",
       "base_ref" => args[:base], "head_ref" => args[:head], "head_sha" => sha,
       "is_draft" => true, "state" => "open", "updated_at" => TIME}
    end
  end

  private

  def run_publish(run, builds:)
    body = {"questions" => [], "title" => "Update report", "body" => PR_BODY}
    runner = Giraffe::Runners::Scripted.new(script(builds).merge("pr_body" => [body, body]))
    Giraffe::Harness.new(run, runner: runner, github: FakeGitHub.new).run
  end
end
