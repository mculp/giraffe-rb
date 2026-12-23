# frozen_string_literal: true

require "json"
require_relative "../branch_name"
require_relative "../run"
require_relative "../workflows/promotion"
require_relative "../../pr_graph/content/content_scan"
require_relative "stack_pr_client"
require_relative "stack_rebaser"

module Giraffe
  module Project
    # Stacked child with its recorded publication; branches are the names a downstream PR may target.
    StackEntry = Data.define(:node, :child, :pub, :branches, :promotable) do
      def run_id = child.id
      def config = child.config
      def status = child.state["status"]
      def base_sha = child.state.dig("runtime", "base_sha") || config["base"]

      # An unfinished or promotable run checks its pull request against the published base, so moving it would pause that run.
      def finished? = %w[delivered draft_pr cancelled].include?(status) && !promotable
    end

    # Loads stack entries for ordered issues from recorded child runs.
    class StackEntries
      def initialize(project)
        @project = project
      end

      def build(issues)
        recorded = project.reload!.state.fetch("children", {})
        issues.filter_map { |issue| entry(issue["id"], record: recorded[issue["id"]]) }
      end

      private

      attr_reader :project

      def repo = project.config["github_repo"]

      def entry(node, record:)
        run_id = record && record["child_run_id"]
        child = run_id && load_child(run_id)
        child && stack_entry(node, child: child)
      end

      def stack_entry(node, child:)
        pub = publication(child)
        promotable = Workflows::Promotion.eligible?(child, view: {"publication" => pub})
        StackEntry.new(node, child, pub, branches(child.id), promotable)
      end

      def branches(run_id)
        [BranchName.for_run(run_id, prefix: project.config["branch_prefix"]), BranchName.legacy_for(run_id)]
      end

      def load_child(run_id)
        path = File.join(project.config["runs_dir"], run_id, "run.jsonl")
        File.file?(path) ? Run.load(path) : nil
      rescue StandardError
        nil
      end

      def publication(child)
        pub = child.coordinator.recorded_view(verify_blobs: false)["publication"]
        pub if pub.is_a?(Hash) && pub["number"] && (pub["repository"].nil? || pub["repository"].casecmp?(repo))
      rescue StandardError
        nil
      end
    end

    # A rewritten open sibling keeps its name. Only replay its descendants onto the tip we pushed.
    StackRoute = Data.define(:target, :path, :rewritten_tip) do
      def changes_base? = path.first != target
    end

    # Finds the base an open stacked PR should now target, given which upstream sibling PRs merged.
    class StackRetargetPlan
      def initialize(project:, entries:, pr_client:)
        @project, @entries, @pr_client, @views = project, entries, pr_client, {}
      end

      def base_of(entry)
        recorded = project.state.dig("runtime", "stack_retargets", entry.node, "to")
        recorded || entry.config.fetch("pr_base") { entry.pub&.dig("base_ref") }
      end

      def target(entry) = route(entry)&.target

      def route(entry)
        base = base_of(entry)
        up = upstream(entry, base: base)
        return unless up
        return follow_rewrite(entry, up: up, base: base) unless merged?(up)
        walk(base: base, up: up, seen: [entry.node], path: [base])
      end

      def view(entry) = views[entry.pub["number"]] ||= pr_client.view(project.config["github_repo"], entry.pub["number"])

      private

      attr_reader :project, :entries, :pr_client, :views

      def follow_rewrite(entry, up:, base:)
        return unless up.pub && view(up)["state"] == "OPEN" && entry.pub["head_sha"]
        pushed = rewrite(up)
        return unless pushed && pushed["branch"] == base
        current = rewrite(entry)&.dig("base_sha") || entry.base_sha
        StackRoute.new(base, [base], pushed["head_sha"]) unless current == pushed["head_sha"]
      end

      def rewrite(entry) = StackRebaseJournal.pushed(project, node: entry.node, run_id: entry.run_id)

      def walk(base:, up:, seen:, path:)
        return destination(base, path: path) unless up && !seen.include?(up.node) && merged?(up)
        nxt = merged_base(up)
        walk(base: nxt, up: upstream(up, base: nxt), seen: seen + [up.node], path: path + [nxt])
      end

      def destination(base, path:)
        StackRoute.new(base, path.uniq, nil) unless base == path.first
      end

      def merged_base(entry)
        live_base = view(entry)["baseRefName"]
        live_base && !live_base.empty? ? live_base : (base_of(entry) || default_base)
      end

      def upstream(entry, base:)
        earlier = entries.take_while { |other| other.node != entry.node }
        earlier.find { |other| other.branches.include?(base) }
      end

      def merged?(entry) = entry.pub && view(entry)["state"] == "MERGED"

      def default_base = project.config.fetch("pr_base", "main")
    end

    # Moves open stacked PRs off merged upstream sibling branches, recording each move durably.
    class StackRetargeter
      ERRORS = [Giraffe::Error, PrGraph::ContractError, JSON::ParserError, SystemCallError].freeze

      def initialize(project, pr_client: nil)
        @project, @pr_client = project, pr_client || StackPrClient.new
      end

      def call(issues)
        entries = StackEntries.new(project).build(issues)
        return {"retargeted" => []} if repo.to_s.empty? || entries.none?(&:pub)
        run(entries.select(&:pub), plan: StackRetargetPlan.new(project: project, entries: entries, pr_client: pr_client))
      end

      private

      attr_reader :project, :pr_client

      def repo = project.config["github_repo"]

      def run(candidates, plan:)
        outcomes = candidates.map { |entry| attempt(entry, plan: plan) }
        errors = outcomes.filter_map { |outcome| outcome["error"] }
        {"retargeted" => outcomes.filter_map { |outcome| outcome["moved"] }}.merge(errors.empty? ? {} : {"retarget_errors" => errors})
      end

      def attempt(entry, plan:)
        route = plan.route(entry)
        route ? retarget(entry, live: plan.view(entry), route: route) : {}
      rescue *ERRORS => e
        {"error" => error_record(entry, from: plan.base_of(entry), target: route&.target, error: e)}
      end

      def retarget(entry, live:, route:)
        return {} unless live["state"] == "OPEN"
        from = live["baseRefName"]
        return {} unless route.path.include?(from)
        return skip(entry, from: from, target: route.target) unless entry.finished?
        {"moved" => reconcile(entry, live: live, route: route)}
      end

      def skip(entry, from:, target:)
        reason = Giraffe::Error.new("skipped: child run is #{entry.status} and may still check its pull request against the published base")
        {"error" => error_record(entry, from: from, target: target, error: reason)}
      end

      def reconcile(entry, live:, route:)
        project.lock(expected_revision: project.state["revision"]) do
          project.check_cancelled!
          StackRebaser.new(project, entry: entry, live: live, route: route).call
          move(entry, from: live["baseRefName"], target: route.target) if route.changes_base?
        end
      end

      def move(entry, from:, target:)
        record = {"pr" => entry.pub["number"], "from" => from, "to" => target}
        pr_client.edit_base(repo, record["pr"], base: target) unless from == target
        project.checkpoint_entry("stack_retargets", key: entry.node, value: record)
        record.merge("issue" => entry.node, "child_run_id" => entry.run_id) unless from == target
      end

      def error_record(entry, from:, target:, error:)
        record = {"issue" => entry.node, "pr" => entry.pub["number"], "from" => from, "to" => target, "error" => PrGraph::ContentScan.redact(error.message)}
        error.respond_to?(:code) ? record.merge("code" => error.code) : record
      end
    end
  end
end
