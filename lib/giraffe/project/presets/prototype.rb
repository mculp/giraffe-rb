# frozen_string_literal: true

require_relative "../child_launcher"

module Giraffe
  module Project
    # One issue run implements every project ticket and opens a single pull request.
    class Prototype < PresetBase
      def tick(preview)
        record = children["project"]
        record ? wait_for_prototype(record) : launch_prototype(preview)
      end

      private

      def wait_for_prototype(record)
        status = child_status(record)
        return finish_project if status == "delivered"
        result(waiting_on: {"project" => [prototype_wait_message(status)]})
      end

      def prototype_wait_message(status)
        return "project pull request is #{status || 'not started'}" unless project.state.dig("child_launches", "project") == "failed"
        error = project.state.dig("child_launch_errors", "project")
        error.is_a?(String) && !error.empty? ? "project pull request launch failed: #{error}" : "project pull request launch failed"
      end

      def launch_prototype(preview)
        outcome = ChildLauncher.new(project, launcher: launcher).launch(node: "project", ticket: project_ticket(preview), kind: "issue")
        result(decisions: [{"action" => "start_issue", "issue" => "project", "milestone" => nil}], launched: [outcome])
      end

      def project_ticket(preview)
        meta = preview["project"].is_a?(Hash) ? preview["project"] : {}
        {"id" => (meta.fetch("id", nil) || "PROJECT").to_s, "title" => (meta.fetch("name", nil) || "Project").to_s,
         "description" => project_description(preview, meta: meta), "url" => meta["url"]}.compact
      end

      def project_description(preview, meta:)
        lines = ["Implement every issue in the Linear project #{meta['name']} in one pull request.", ""]
        (lines + sections(preview) + [""]).join("\n")
      end

      def sections(preview)
        issues, milestones = rows(preview["issues"]), rows(preview["milestones"])
        assigned = milestones.flat_map { |milestone| Array(milestone["issue_ids"]) }
        milestone_sections(preview, issues: issues, milestones: milestones) + unassigned_section(preview, issues: issues, assigned: assigned)
      end

      def milestone_sections(preview, issues:, milestones:)
        milestones.filter_map do |milestone|
          members = issues.select { |issue| Array(milestone["issue_ids"]).include?(issue["id"]) }
          next if members.empty?
          ["## #{milestone['name']}", *members.map { |issue| issue_section(issue, preview: preview) }]
        end
      end

      def unassigned_section(preview, issues:, assigned:)
        unassigned = issues.reject { |issue| assigned.include?(issue["id"]) }
        unassigned.empty? ? [] : [["## Other issues", *unassigned.map { |issue| issue_section(issue, preview: preview) }]]
      end

      def issue_section(issue, preview:)
        blockers = rows(preview["blockers"]).select { |edge| edge["blocked"] == issue["id"] }.map { |edge| edge["blocker"] }
        ["### #{issue['id']} — #{issue['title']}", ("Blocked by: #{blockers.join(', ')}" if blockers.any?), issue["url"], issue["description"].to_s].compact.join("\n\n")
      end
    end
  end
end
