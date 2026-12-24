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

          def runs = rest.runs.map { |row| run(row) }

          private

          attr_reader :state, :origin, :rest

          def head = rest.pull.dig("head", "sha")

          def run(row)
            {"databaseId" => row["id"], "number" => row["id"] - 5_000, "attempt" => 1, "headSha" => row["head_sha"], "headBranch" => row["head_branch"], "status" => row["status"],
             "conclusion" => row["conclusion"].to_s, "name" => row["name"], "workflowName" => row["name"], "displayTitle" => state.dig("pull", "title"), "event" => row["event"],
             "createdAt" => row["created_at"], "startedAt" => row["created_at"], "updatedAt" => row["created_at"], "url" => row["html_url"], "jobs" => jobs(row["head_sha"])}
          end

          def names(row)
            {"id" => row["node_id"], "number" => row["number"], "title" => row["title"], "body" => row["body"], "url" => row["html_url"],
             "state" => row["state"].upcase, "isDraft" => row["draft"], "createdAt" => row["created_at"], "updatedAt" => row["updated_at"],
             "author" => {"login" => AUTHOR["login"], "is_bot" => false}, "labels" => [], "assignees" => [], "closed" => false, "closedAt" => nil, "mergedAt" => nil, "mergedBy" => nil}
          end

          def branches(row)
            {"headRefName" => row.dig("head", "ref"), "headRefOid" => row.dig("head", "sha"), "baseRefName" => row.dig("base", "ref"),
             "mergeable" => "MERGEABLE", "mergeStateStatus" => row["mergeable_state"].upcase, "reviewDecision" => "", "reviewRequests" => []}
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

          def jobs(sha)
            rest.jobs(sha).map { |job| {"databaseId" => job["id"], "name" => job["name"], "status" => job["status"], "conclusion" => job["conclusion"].to_s} }
          end
        end
      end
    end
  end
end
