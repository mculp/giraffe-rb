# frozen_string_literal: true

require_relative "../workflows/contract"
require_relative "../../../scripts/content_scan"

module Giraffe
  class GraphRollup
    # Additive read-only project mode, launch errors, and per-child PR metadata for roll-ups.
    module ProjectFields
      GITHUB_PR_REPO = /\A[\w.-]+\/[\w.-]+\z/

      def self.parent_fields(run)
        {"project_mode" => project_mode(run), "child_launch_errors" => launch_errors(run)}.compact
      end

      def self.child_fields(parent, node:, child:, snapshot:)
        retargeted = retargeted_base(parent, node: node)
        base = {"retargeted_base" => retargeted}.compact
        return base unless child&.state&.dig("kind") == "issue"
        base.merge(issue_pr_fields(child, snapshot: snapshot, retargeted: retargeted)).compact
      end

      def self.project_mode(run)
        return unless run.state["kind"] == "project"
        mode = resolved_mode(run.workflow)
        mode if Workflows::Contract::PROJECT_MODES.include?(mode)
      end

      def self.resolved_mode(workflow)
        Workflows::Contract.project_mode(workflow) || preset_mode(workflow)
      end

      def self.preset_mode(workflow)
        Workflows::Contract::PROJECT_PRESETS[workflow["id"]] if workflow.is_a?(Hash)
      end

      def self.launch_errors(run)
        raw = run.state["child_launch_errors"]
        return unless raw.is_a?(Hash)
        errors = raw.each_with_object({}) { |(node, message), out| record_error(out, node: node, message: message) }
        errors unless errors.empty?
      end

      def self.record_error(out, node:, message:)
        text = nonblank(message)
        out[node.to_s] = PrGraph::ContentScan.redact(text) if text
      end

      def self.issue_pr_fields(child, snapshot:, retargeted:)
        pub = publication_for(child, snapshot: snapshot)
        {"pr_base" => pr_base_for(child, pub: pub, retargeted: retargeted), "pr_url" => pr_url_for(pub)}
      end

      def self.pr_base_for(child, pub:, retargeted:)
        retargeted || nonblank(child.state.dig("config", "pr_base")) || nonblank(pub&.dig("base_ref"))
      end

      def self.publication_for(child, snapshot:)
        return snapshot["publication"] if snapshot.is_a?(Hash) && snapshot.key?("publication")
        child.coordinator.recorded_view(verify_blobs: false)["publication"]
      rescue StandardError
        nil
      end

      def self.pr_url_for(pub)
        "https://github.com/#{pub['repository']}/pull/#{pub['number']}" if github_pr?(pub)
      end

      def self.github_pr?(pub)
        pub.is_a?(Hash) && pub["github_com"] == true &&
          pub["repository"].is_a?(String) && pub["repository"].match?(GITHUB_PR_REPO) &&
          pub["number"].to_s.match?(/\A\d+\z/)
      end

      def self.retargeted_base(parent, node:)
        nonblank(parent.state.dig("runtime", "stack_retargets", node, "to"))
      end

      def self.nonblank(value)
        trimmed = value.strip if value.is_a?(String)
        trimmed unless trimmed.nil? || trimmed.empty?
      end
    end
  end
end
