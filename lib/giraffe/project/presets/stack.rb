# frozen_string_literal: true

require_relative "../../git"
require_relative "../stack_retargeter"

module Giraffe
  module Project
    # One issue run per ticket, in blocker order, each based on the previous delivered PR branch.
    class Stack < PresetBase
      def tick(preview)
        issues = ordered_issues(preview)
        @retargets = StackRetargeter.new(project, pr_client: pr_client).call(issues)
        stack_run(issues).merge(retargets)
      end

      private

      attr_reader :retargets

      def subject = "stack issue"

      def stack_run(issues, previous: nil)
        issue, *rest = issues
        return finish_project unless issue
        status = child_status(issue["id"])
        return start_issue(issue, previous: previous) unless status
        status == "delivered" ? stack_run(rest, previous: issue["id"]) : result(waiting_on: waiting(issue["id"], status: status))
      end

      def start_issue(issue, previous:)
        problem = previous && blocker(previous)
        return result(waiting_on: {issue["id"] => [problem]}) if problem
        launch_issue(issue["id"], ticket: issue_ticket(issue), overrides: previous && base_for(previous))
      end

      def blocker(previous)
        status = child_status(previous)
        return "previous stack pull request is #{status || 'not started'}" unless status == "delivered"
        "waiting for #{previous} to retarget" if retargets["retarget_errors"].to_a.any? { |error| error["issue"] == previous }
      end

      def base_for(previous)
        record = children.fetch(previous)
        rebased = StackRebaseJournal.pushed(project, node: previous, run_id: record["child_run_id"])
        return {"base" => rebased["head_sha"], "pr_base" => rebased["branch"]} if rebased
        {"base" => delivered_sha(record), "pr_base" => branch_for(record["child_run_id"])}
      end

      def delivered_sha(record)
        publication_sha(record) || Git.new.resolve_commit(project.config["repo"], ref: branch_for(record["child_run_id"]))
      end

      def publication_sha(record)
        child = outcomes.load_child(record["child_run_id"])
        child&.coordinator&.recorded_view(verify_blobs: false)&.dig("publication", "head_sha")
      rescue StandardError
        nil
      end

      def issue_ticket(issue)
        {"id" => issue["id"], "title" => issue["title"], "description" => issue["description"].to_s, "url" => issue["url"]}.compact
      end

      def branch_for(child_run_id) = BranchName.for_run(child_run_id, prefix: project.config["branch_prefix"])

      # Stable topological order: blockers precede the issues they block; otherwise Linear's order is kept.
      def ordered_issues(preview)
        issues = rows(preview["issues"])
        ordered = issue_order(issues, blockers: rows(preview["blockers"]))
        ordered + issues.reject { |issue| ordered.include?(issue) }
      end

      def issue_order(issues, blockers:)
        remaining, ids = issues.dup, issues.map { |issue| issue["id"] }
        edges = blockers.select { |edge| ids.include?(edge["blocker"]) && ids.include?(edge["blocked"]) }
        [].tap { |ordered| consume(ordered, remaining: remaining, edges: edges) }
      end

      def consume(ordered, remaining:, edges:)
        while (ready = next_ready(remaining, edges: edges))
          ordered << ready
          remaining.delete(ready)
        end
      end

      def next_ready(remaining, edges:)
        remaining.find { |issue| edges.none? { |edge| edge["blocked"] == issue["id"] && remaining.any? { |row| row["id"] == edge["blocker"] } } }
      end
    end
  end
end
