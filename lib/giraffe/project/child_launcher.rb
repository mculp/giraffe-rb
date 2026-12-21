# frozen_string_literal: true

require "securerandom"
require "fileutils"
require_relative "scheduler"

module Giraffe
  module Project
    # Crash-safe launch of one child run for a parent (project or milestone) node. Only the scheduler tick calls
    # #launch; read, expand and reconnect code uses #children / Run.load and never launches or creates anything.
    #
    # Under the parent's writer lock the launch intent (a pre-assigned child_run_id and a request_id) is recorded
    # first, then the child run is created and handed to Background, then the handoff result is recorded.
    class ChildLauncher
      BACKGROUND_LAUNCH = lambda do |child, revision, initial:|
        initial ? Background.launch_initial(child, revision: revision) : Background.launch(child, revision: revision)
      end

      CHILD_KIND = {"project" => "milestone", "milestone" => "issue"}.freeze
      ALLOWED_KINDS = {"project" => %w[milestone issue], "milestone" => %w[issue]}.freeze
      RECORDABLE = (Scheduler::OUTCOMES + %w[parked failed]).freeze

      def initialize(parent, launcher: nil)
        @parent = parent
        @launcher = launcher
      end

      def self.children(parent) = parent.state.fetch("children", {})

      def launch(node:, ticket:, **options)
        parent.lock(expected_revision: options[:expected_revision]) { perform_launch(node.to_s, ticket: ticket, options: options) }
      end

      def record_outcome(node:, outcome:, expected_revision: nil)
        names = validate_outcomes(outcome)
        parent.lock(expected_revision: expected_revision) { merge_outcome(node.to_s, names: names) }
      end

      private

      attr_reader :parent

      def perform_launch(node, ticket:, options:)
        parent.check_cancelled!
        record = intent(node)
        handed = hand_off(node, record: record, ticket: ticket, options: options)
        record.slice("child_run_id", "request_id").merge("node" => node, "launched" => handed)
      end

      def children = parent.state.fetch("children", {})
      def launches = parent.state.fetch("child_launches", {})

      def resolve_kind(override)
        parent_kind = parent.state["kind"]
        allowed = ALLOWED_KINDS.fetch(parent_kind) { raise Error, "only a project or milestone run launches children" }
        chosen = (override || CHILD_KIND.fetch(parent_kind)).to_s
        raise Error, "invalid child kind #{chosen} for #{parent_kind}" unless allowed.include?(chosen)
        chosen
      end

      def validate_outcomes(outcome)
        names = Array(outcome).map(&:to_s)
        bad = names - RECORDABLE
        raise Error, "unknown child outcome: #{bad.join(', ')}" unless bad.empty?
        names
      end

      def merge_outcome(node, names:)
        record = children.fetch(node) { raise Error, "no child recorded for node #{node}" }
        merged = (Array(record["outcome"]) + names).uniq
        return merged if merged == Array(record["outcome"])
        parent.update(children: children.merge(node => record.merge("outcome" => merged)))
        merged
      end

      def intent(node)
        return children[node] if children[node]
        record = {"child_run_id" => SecureRandom.uuid, "request_id" => "launch-#{SecureRandom.hex(8)}", "outcome" => nil}
        parent.update(children: children.merge(node => record), child_launches: launches.merge(node => "intent"))
        record
      end

      def hand_off(node, record:, ticket:, options:)
        return false unless launches.fetch(node, "intent") == "intent"
        child = child_run(record["child_run_id"], ticket: ticket, kind: resolve_kind(options[:kind]), overrides: options[:config_overrides])
        return mark_started(node, launched: false) unless child.state["status"] == "queued"
        spawn_child(node, child: child)
      end

      def spawn_child(node, child:)
        launcher.call(child, nil, initial: true)
        mark_started(node, launched: true)
      rescue StandardError => error
        mark(node, result: "failed", error: PrGraph::ContentScan.redact(error.message))
        false
      end

      def mark_started(node, launched:)
        mark(node, result: "started")
        launched
      end

      def mark(node, result:, error: nil)
        fields = {child_launches: launches.merge(node => result)}
        fields[:child_launch_errors] = parent.state.fetch("child_launch_errors", {}).merge(node => error) if error
        parent.update(**fields)
      end

      def child_run(id, ticket:, kind:, overrides:)
        path = File.join(parent.config["runs_dir"], id, "run.jsonl")
        return Run.load(path) if File.file?(path)
        remove_empty_dir(File.dirname(path))
        Run.start(child_config(overrides), ticket: ticket, id: id, deferred: true, kind: kind, parent_run_id: parent.id)
      end

      def remove_empty_dir(dir)
        Dir.rmdir(dir) if File.directory?(dir) && Dir.empty?(dir)
      end
      def child_config(overrides) = overrides ? Config.new(parent.config.data.merge(overrides), resolved: true) : parent.config

      def launcher
        @launcher ||= begin
          require_relative "../controller/background"
          BACKGROUND_LAUNCH
        end
      end
    end
  end
end
