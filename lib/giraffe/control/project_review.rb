# frozen_string_literal: true

require "digest"
require "securerandom"
require_relative "../controller/request"
require_relative "../git"
require_relative "../project/driver"
require_relative "../project/pinned_snapshot"
require_relative "../project/preview"
require_relative "review"

module Giraffe
  class Control
    # Reviews and starts a Linear project run from the panel or control API.
    # Pins the reviewed canonical project graph once at launch, refuses unschedulable graphs
    # (missing links or cycles), and runs the first scheduler tick idempotently.
    class ProjectReview
      def initialize(config, input, launcher: nil)
        @config, @input, @launcher, @git = config, input, launcher, Git.new
        @preview = validate_project(input["project"])
      end

      def call
        @workflow = Workflows::Library.new(@config).resolve(@input["workflow_id"])
        @sha = resolve
        verify_origin if @config["runner"] == "claude"
        verify_checkout
        @input["action"] == "review" ? summary : start
      end

      private

      def validate_project(raw)
        raise Refusal, "ticket" unless raw.is_a?(Hash) && raw["project"].is_a?(Hash)
        raise Refusal, "ticket" if raw.dig("project", "id").to_s.strip.empty? || raw.dig("project", "name").to_s.strip.empty?
        validate_issues!(raw["issues"])
        raise Refusal, "sensitive" if PrGraph::ContentScan.violation(raw, JSON.generate(raw))
        Project::Preview.build(raw)
      end

      MAX_ISSUES = 200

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
        meta = @preview.fetch("project")
        {"id" => meta["id"].to_s, "title" => meta["name"].to_s, "description" => "Linear project #{meta['name']}", "url" => meta["url"]}.compact
      end

      def resolve
        @git.resolve_commit(@config["repo"], ref: @config["base"])
      rescue Error
        raise Refusal, "base"
      end

      def verify_origin
        url = @git.call(@config["repo"], "remote", "get-url", "--push", "--all", "origin")
        name = url[Review::GITHUB_ORIGIN, 1]
        raise Refusal, "origin" unless name&.delete_suffix(".git")&.casecmp?(@config["github_repo"])
      rescue Error
        raise Refusal, "origin"
      end

      def verify_checkout
        @git.clean!(@config["repo"])
      rescue Error
        raise Refusal, "dirty"
      end

      def canonical = Project::PinnedSnapshot.canonical(@preview)

      def fingerprint(id)
        Digest::SHA256.hexdigest(JSON.generate([id, @config.data, canonical, @sha, @workflow["digest"]]))
      end

      def summary
        id = SecureRandom.uuid
        {"project" => Review.project(@config), "ticket" => ticket.slice("id", "title"), "project_graph" => public_preview,
         "workflow" => @workflow, "base_sha" => @sha, "fingerprint" => fingerprint(id), "request_id" => id}
      end

      def public_preview
        @preview.merge(
          "issues" => Array(@preview["issues"]).map { |i| i.is_a?(Hash) ? i.except("description") : i },
          "snapshot_too_large" => !Project::PinnedSnapshot.fits?(@preview)
        )
      end

      def start
        check_start!
        pinned_cfg = Config.new(@config.data.merge("base" => @sha), resolved: true).pinned(@workflow)
        run_id = launch_request(pinned_cfg).once(SecureRandom.uuid) { |id| create_and_tick(pinned_cfg, id) }
        {"status" => "accepted", "run_id" => run_id, "request_id" => @input["request_id"]}
      end

      def launch_request(pinned_cfg)
        Request.new(@config["runs_dir"], @input["request_id"], ["project_start", pinned_cfg.data, canonical])
      end

      def check_start!
        raise Refusal, "dry_run" if @config["dry_run"]
        raise Refusal, "invalid" unless PrGraph::EventLog::UUID.match?(@input["request_id"].to_s)
        raise Refusal, "changed" unless @input["fingerprint"] == fingerprint(@input["request_id"])
        raise Refusal, "ticket" unless Project::PinnedSnapshot.fits?(@preview)
        raise Refusal, "project_unschedulable" unless @preview["schedulable"]
      end

      def create_and_tick(pinned_cfg, id)
        run = Run.start(pinned_cfg, ticket: ticket, id: id, deferred: true, kind: "project")
        Project::PinnedSnapshot.pin(run, graph: @preview)
        Project::Driver.new(run, launcher: @launcher).tick
        run.id
      end
    end
  end
end
