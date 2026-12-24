# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      module Gh
        # The names that gh's own --json flag uses for a pull request and its checks.
        class JsonView
          BUCKETS = {"success" => "pass", "failure" => "fail"}.freeze

          def initialize(state, origin:)
            @state, @origin = state, origin
            @rest = RestView.new(state, origin: origin)
          end

          def pull
            row = rest.pull
            names(row).merge(branches(row), activity(row), changes(row))
          end

          def checks
            rest.check_runs(head).map do |run|
              result = run.values_at("conclusion", "status").compact.first
              {"name" => run["name"], "state" => result.upcase, "bucket" => BUCKETS.fetch(result, "pending"), "link" => run["details_url"], "workflow" => "ci",
               "startedAt" => run["started_at"], "completedAt" => run["completed_at"], "description" => "", "event" => "pull_request"}
            end
          end

          # One workflow run for each commit that CI has seen, newest first.
          def runs
            state["commits"].to_a.reverse.map { |sha, row| run(sha, row: row) }
          end

          def run(sha, row:)
            done = row["jobs"].all? { |job| job["conclusion"] }
            {"databaseId" => row["run"], "headSha" => sha, "headBranch" => state.dig("pull", "head"), "status" => done ? "completed" : "in_progress",
             "conclusion" => (row["jobs"].all? { |job| job["conclusion"] == "success" } ? "success" : "failure" if done).to_s, "name" => "ci", "workflowName" => "ci",
             "event" => "pull_request", "createdAt" => row["pushed_at"], "url" => "https://github.com/#{state['repo']}/actions/runs/#{row['run']}", "jobs" => jobs(row)}
          end

          private

          attr_reader :state, :origin, :rest

          def head = rest.pull.dig("head", "sha")

          def names(row)
            {"id" => row["node_id"], "number" => row["number"], "title" => row["title"], "body" => row["body"], "url" => row["html_url"],
             "state" => row["state"].upcase, "isDraft" => row["draft"], "createdAt" => row["created_at"], "updatedAt" => row["updated_at"],
             "author" => {"login" => AUTHOR["login"], "is_bot" => false}, "labels" => [], "assignees" => [], "mergedAt" => nil}
          end

          def branches(row)
            {"headRefName" => row.dig("head", "ref"), "headRefOid" => row.dig("head", "sha"), "baseRefName" => row.dig("base", "ref"),
             "mergeable" => "MERGEABLE", "mergeStateStatus" => "CLEAN", "reviewDecision" => "", "reviewRequests" => []}
          end

          def activity(row)
            rollup = rest.check_runs(row.dig("head", "sha")).map { |run| {"__typename" => "CheckRun", "name" => run["name"], "status" => run["status"].upcase, "conclusion" => run["conclusion"].to_s.upcase, "detailsUrl" => run["details_url"], "workflowName" => "ci"} }
            {"statusCheckRollup" => rollup, "comments" => said(rest.comments), "reviews" => said(rest.reviews), "latestReviews" => said(rest.reviews).last(1)}
          end

          def said(rows)
            rows.map { |row| {"id" => row["node_id"], "author" => {"login" => row.dig("user", "login").delete_suffix("[bot]")}, "body" => row["body"], "createdAt" => row["created_at"], "submittedAt" => row["submitted_at"], "state" => row["state"], "commit" => {"oid" => row["commit_id"]}, "url" => row["html_url"]}.compact }
          end

          def changes(row)
            base, head = row.dig("base", "ref"), row.dig("head", "sha")
            files = origin.files(base, head: head).map { |file| {"path" => file["filename"]} }
            {"files" => files, "changedFiles" => files.size, "commits" => origin.commits(base, head: head).map { |commit| {"oid" => commit["sha"], "messageHeadline" => commit.dig("commit", "message")} }}
          end

          def jobs(row)
            row["jobs"].map { |job| {"databaseId" => job["id"], "name" => job["name"], "status" => job["status"], "conclusion" => job["conclusion"].to_s} }
          end
        end
      end
    end
  end
end
