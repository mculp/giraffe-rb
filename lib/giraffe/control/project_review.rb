# frozen_string_literal: true

require "securerandom"
require_relative "../controller/request"
require_relative "../project/driver"
require_relative "../project/pinned_snapshot"
require_relative "../project/preview"
require_relative "review"

module Giraffe
  class Control
    # The reviewed graph is pinned at launch. The launch receipt covers the first scheduler tick.
    class ProjectReview
      MAX_ISSUES = 200

      def initialize(config, input:, launcher: nil, target: ReviewTarget.new(config))
        @config, @input, @launcher, @target = config, input, launcher, target
        @preview = validate_project(input["project"])
      end

      def call
        resolved = target.resolve(input["workflow_id"])
        input["action"] == "review" ? summary(resolved) : start(resolved)
      end

      private

      attr_reader :config, :input, :launcher, :target, :preview

      def validate_project(raw)
        raise Refusal, "ticket" unless raw.is_a?(Hash) && raw["project"].is_a?(Hash)
        raise Refusal, "ticket" if raw.dig("project", "id").to_s.strip.empty? || raw.dig("project", "name").to_s.strip.empty?
        validate_issues!(raw["issues"])
        raise Refusal, "sensitive" if PrGraph::ContentScan.violation(raw, JSON.generate(raw))
        Project::Preview.build(raw)
      end

      def validate_issues!(issues)
        list = Array(issues)
        raise Refusal, "ticket" if list.size > MAX_ISSUES
        list.each { |row| validate_issue!(row) }
      end

      def validate_issue!(row)
        raise Refusal, "ticket" unless row.is_a?(Hash) && row["id"].is_a?(String) && !row["id"].empty?
        desc = row["description"]
        raise Refusal, "ticket" if desc && (!desc.is_a?(String) || desc.bytesize > Tickets::Validated::MAX_BYTES)
      end

      def ticket
        meta = preview.fetch("project")
        {"id" => meta["id"].to_s, "title" => meta["name"].to_s, "description" => "Linear project #{meta['name']}", "url" => meta["url"]}.compact
      end

      def canonical = Project::PinnedSnapshot.canonical(preview)

      def summary(resolved)
        id = SecureRandom.uuid
        {"project" => Review.project(config), "ticket" => ticket.slice("id", "title"), "project_graph" => public_preview,
         "workflow" => resolved.workflow, "base_sha" => resolved.sha, "fingerprint" => resolved.fingerprint(id, subject: canonical), "request_id" => id}
      end

      def public_preview
        preview.merge(
          "issues" => Array(preview["issues"]).map { |issue| issue.is_a?(Hash) ? issue.except("description") : issue },
          "snapshot_too_large" => !Project::PinnedSnapshot.fits?(preview)
        )
      end

      def start(resolved)
        check_start!(resolved)
        pinned = resolved.pinned_config
        run_id = launch_request(pinned).once(SecureRandom.uuid) { |id| create_and_tick(pinned, id: id) }
        {"status" => "accepted", "run_id" => run_id, "request_id" => input["request_id"]}
      end

      def launch_request(pinned)
        Request.new(config["runs_dir"], id: input["request_id"], payload: ["project_start", pinned.data, canonical])
      end

      def check_start!(resolved)
        resolved.validate_launch!(input) { canonical }
        raise Refusal, "ticket" unless Project::PinnedSnapshot.fits?(preview)
        raise Refusal, "project_unschedulable" unless preview["schedulable"]
      end

      def create_and_tick(pinned, id:)
        run = Run.start(pinned, ticket: ticket, id: id, deferred: true, kind: "project")
        Project::PinnedSnapshot.pin(run, graph: preview)
        Project::Driver.new(run, launcher: launcher).tick
        run.id
      end
    end
  end
end
