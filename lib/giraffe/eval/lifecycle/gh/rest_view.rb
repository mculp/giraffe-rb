# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      module Gh
        # The state in the shapes of GitHub's REST API.
        class RestView
          APP = {"id" => 15_368, "slug" => "github-actions", "name" => "GitHub Actions"}.freeze

          def initialize(state, origin:)
            @state, @origin = state, origin
          end

          def repository
            {"id" => 1, "node_id" => "R_shop", "name" => repo.split("/").last, "full_name" => repo, "default_branch" => "main",
             "private" => true, "html_url" => "https://github.com/#{repo}"}
          end

          def pull
            row = state["pull"] or raise Refused, "Not Found (HTTP 404)"
            row.slice("title", "body", "state", "draft", "created_at", "updated_at")
              .merge(identity, refs(row), "user" => AUTHOR, "merged" => false, "mergeable" => true, "mergeable_state" => merge_state(row), "labels" => [])
          end

          # One workflow run for each commit that CI has seen, newest first.
          def runs
            state["commits"].to_a.reverse.map do |sha, row|
              done = row["jobs"].all? { |job| job["conclusion"] }
              {"id" => row["run"], "name" => "ci", "event" => "pull_request", "head_sha" => sha, "head_branch" => state.dig("pull", "head"), "created_at" => row["pushed_at"],
               "status" => done ? "completed" : "in_progress", "conclusion" => (passed?(sha) ? "success" : "failure" if done), "html_url" => "https://github.com/#{repo}/actions/runs/#{row['run']}"}
            end
          end

          def check_runs(sha) = jobs(sha).map { |job| check_run(job, sha: sha) }

          def check_run(job, sha:)
            url = "https://github.com/#{repo}/actions/runs/#{run_id(sha)}/job/#{job['id']}"
            job.slice("id", "name", "status", "conclusion", "started_at", "completed_at")
              .merge("node_id" => "CR_#{job['id']}", "head_sha" => sha, "details_url" => url, "html_url" => url, "app" => APP, "output" => {"title" => nil, "summary" => nil, "text" => nil})
          end

          def comments = state["comments"].map { |row| comment(row) }

          def reviews
            state["reviews"].map { |row| comment(row).merge("node_id" => "PRR_#{row['id']}", "state" => "COMMENTED", "commit_id" => row["sha"], "submitted_at" => row["at"]) }
          end

          def review_comments = state["threads"].flat_map { |thread| thread["comments"].map { |row| review_comment(row, thread: thread) } }

          # GitHub moves commit_id to the head while the comment still applies, and leaves original_commit_id.
          def review_comment(row, thread:)
            first = thread["comments"].first["id"]
            comment(row).merge("node_id" => "PRRC_#{row['id']}", "path" => thread["path"], "line" => (thread["line"] unless thread["outdated"]), "pull_request_review_id" => review_id(row),
                               "original_line" => thread["line"], "commit_id" => thread["outdated"] ? row["sha"] : pull.dig("head", "sha"),
                               "original_commit_id" => row["sha"], "in_reply_to_id" => (first unless first == row["id"])).compact
          end

          def comment(row)
            {"id" => row["id"], "node_id" => "IC_#{row['id']}", "body" => row["body"], "user" => row["by"], "created_at" => row["at"],
             "updated_at" => row["at"], "html_url" => "https://github.com/#{repo}/pull/#{Pull::NUMBER}#comment-#{row['id']}"}
          end

          def jobs(sha) = state.dig("commits", sha, "jobs").to_a
          def run_id(sha) = state.dig("commits", sha, "run")

          private

          attr_reader :state, :origin

          def repo = state["repo"]
          def passed?(sha) = jobs(sha).any? && jobs(sha).all? { |job| job["conclusion"] == "success" }
          # The bot's comments on a commit came with its review of that commit.
          def review_id(row) = (state["reviews"].find { |review| review["sha"] == row["sha"] && review["by"] == row["by"] } || {})["id"]

          # What GitHub says beside the merge button.
          def merge_state(row)
            return "draft" if row["draft"]
            passed?(origin.head(row["head"])) ? "clean" : "unstable"
          end

          def identity = {"id" => 7_007, "node_id" => "PR_7", "number" => Pull::NUMBER, "html_url" => "https://github.com/#{repo}/pull/#{Pull::NUMBER}"}
          def refs(row) = {"base" => ref(row["base"]), "head" => ref(row["head"])}
          def ref(branch) = {"ref" => branch, "sha" => origin.head(branch), "repo" => repository}
        end
      end
    end
  end
end
