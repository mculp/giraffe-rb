# frozen_string_literal: true

require_relative "../../git"
require_relative "../child_launcher"
require_relative "../stack_retargeter"

module Giraffe
  module Project
    # One issue run per ticket, in blocker order, each based on the previous delivered PR branch.
    class Stack < PresetBase
      def tick(preview)
        issues = ordered_issues(preview)
        state = stack_run(issues)
        with_retargets(issues, result: state == :continue ? finish_project : state)
      end

      private

      def with_retargets(issues, result:)
        out = StackRetargeter.new(project, pr_client: pr_client).call(issues)
        errors = out["retarget_errors"]
        result.merge("retargeted" => out["retargeted"]).merge(errors.to_a.empty? ? {} : {"retarget_errors" => errors})
      end

      def stack_run(issues, previous: nil)
        issue, *rest = issues
        return :continue unless issue
        outcome = stack_step(issue, record: children[issue["id"]], previous: previous)
        return outcome unless outcome == :continue
        stack_run(rest, previous: children.fetch(issue["id"], nil) || previous)
      end

      def stack_step(issue, record:, previous:)
        return wait_for_issue(issue, record: record) if record
        return wait_for_previous(issue, previous: previous) if previous && !delivered?(previous)
        launch_issue(issue, previous: previous)
      end

      def wait_for_issue(issue, record:)
        return :continue if delivered?(record)
        result(waiting_on: {issue["id"] => [stack_wait_message(issue, record: record)]})
      end

      def stack_wait_message(issue, record:)
        return "stack issue is #{child_status(record) || 'not started'}" unless project.state.dig("child_launches", issue["id"]) == "failed"
        error = project.state.dig("child_launch_errors", issue["id"])
        error.is_a?(String) && !error.empty? ? "stack issue launch failed: #{error}" : "stack issue launch failed"
      end

      def wait_for_previous(issue, previous:)
        result(waiting_on: {issue["id"] => ["previous stack pull request is #{child_status(previous) || 'not started'}"]})
      end

      def launch_issue(issue, previous:)
        overrides = previous && {"base" => delivered_sha(previous), "pr_base" => branch_for(previous["child_run_id"])}
        outcome = ChildLauncher.new(project, launcher: launcher).launch(node: issue["id"], ticket: issue_ticket(issue), kind: "issue", config_overrides: overrides)
        result(decisions: [{"action" => "start_issue", "issue" => issue["id"], "milestone" => nil}], launched: [outcome])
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
