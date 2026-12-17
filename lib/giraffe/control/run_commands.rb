# frozen_string_literal: true

require_relative "run_input"
require_relative "../workflows/contract"
require_relative "stack_pr_base"

module Giraffe
  class Control
    # The same rules drive buttons and admission. The controller rechecks
    # revisions under the real writer lock. A UI snapshot is never a lease.
    class RunCommands
      EDITS = RunInput::EDITS
      COMMANDS = (%w[answer approve request_changes resume promote cancel sync] + EDITS).freeze

      def initialize(config)
        @config = config
      end

      def available(run, snapshot:)
        return [] if snapshot["status"] == "unconfirmed" || Run.inspected?(run.path) || !compatible?(run)
        busy = writing?(run)
        actions = busy || config["store"] == "local" ? [] : ["sync"]
        actions + writer_actions(run, snapshot: snapshot, busy: busy)
      end

      def change(input)
        RunInput.check!(input, commands: COMMANDS)
        run = lookup(input["id"])
        command = input.fetch("action")
        dispatch(run, command: command, input: input)
      end

      def open_project(id)
        run = lookup(id)
        raise Refusal, "unavailable" unless run.state["kind"] == "project" && !run.cancel_requested? && run.state["status"] != "cancelled"
        run
      end

      private

      attr_reader :config

      def controller_for(command, input:)
        revision = EDITS.include?(command) ? input["expected_revision"] : input["revision"]
        opts = {background: %w[resume promote].include?(command), request_id: input["request_id"],
                expected_revision: revision, actor: input["actor"]}
        Controller.new(command == "resume" ? opts.merge(recovery_options(input)) : opts)
      end

      def recovery_options(input)
        input.slice(*RunInput::RECOVERY).select { |_, value| value }.transform_keys(&:to_sym)
      end

      def interaction(questions)
        return "resume" if questions.empty?
        questions.first["kind"] == "approval" ? "approve" : "answer"
      end

      # A run can have a restored folder name. Resolve it by journal identity
      # before opening its backend or allowing a write.
      def lookup(id)
        catalog = Observer::Catalog.new(config["runs_dir"])
        catalog.rows
        run = catalog.open(id)
        raise Refusal, Run.inspected?(run.path) ? "unavailable" : "project" unless !Run.inspected?(run.path) && compatible?(run)
        Run.load(run.path)
      end

      def compatible?(run)
        saved = run.state.fetch("config")
        ignored = %w[base pr_base workflow_snapshot max_active_milestones max_active_issues per_milestone_cap] + Workflows::Settings::KEYS
        return false if config.data.fetch("dry_run", nil) || saved.except(*ignored) != config.data.except(*ignored)
        return false unless catalog_preserved?(saved)
        base_allowed?(saved) && pr_base_allowed?(run, saved: saved)
      end

      def base_allowed?(saved) = saved["base"] == config["base"] || PrGraph::EventLog::GIT_SHA.match?(saved["base"].to_s)
      def pr_base_allowed?(run, saved:) = saved["pr_base"] == config["pr_base"] || StackPrBase.allowed?(config, run: run, saved: saved)

      # A run executes its pinned copy. New choices are harmless, but
      # removing or replacing an old capability must still revoke control.
      def catalog_preserved?(saved)
        saved.fetch("workflow_checks", {}) <= (config.data.fetch("workflow_checks", nil) || {}) &&
          saved.fetch("workflow_tools", {}) <= (config.data.fetch("workflow_tools", nil) || {}) &&
          (saved.fetch("workflow_models", []) - Array(config["workflow_models"])).empty?
      end

      def writer_actions(run, snapshot:, busy:)
        return ["promote"] if !busy && Workflows::Promotion.available?(run, snapshot: snapshot)
        return [] if snapshot.fetch("terminal", nil) || %w[planned verified draft_pr cancelled delivered].include?(run.state["status"]) || run.cancel_requested?
        return ["cancel"] + (busy ? [] : ["project_tick"]) if run.state["kind"] == "project"
        return (snapshot["publication"] && !busy ? ["resume"] : []) if !continuing?(run, nodes: snapshot.fetch("nodes")) && completed?(snapshot.fetch("nodes"), id: "PUBLISH")
        ["cancel"] + (busy ? [] : [interaction(run.state["questions"])])
      end

      # True when the pinned workflow finishes at DONE and DONE is not yet completed (legacy runs have no workflow).
      def continuing?(run, nodes:) = run.workflow&.dig("finish") == "DONE" && !completed?(nodes, id: "DONE")

      def completed?(nodes, id:) = nodes.any? { |n| n["id"] == id && n["status"] == "completed" }

      def writing?(run)
        path = File.join(run.directory, "harness.lock")
        return false unless File.exist?(path)
        File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) { |file| !file.flock(File::LOCK_SH | File::LOCK_NB) }
      end

      def dispatch(run, command:, input:)
        args = arguments(command, input: input)
        outcome = controller_for(command, input: input).change(run, command: command, args: args) { admit(run, command: command, input: input) }
        return outcome.merge("run_id" => run.id) if outcome && (EDITS + %w[request_changes]).include?(command)
        {"status" => "accepted", "run_id" => run.id, "request_id" => input["request_id"]}
      end

      def arguments(command, input:)
        return input["answers"].map { |r| [r.fetch("question_id"), r.fetch("answer")] } if command == "answer" && input["answers"]
        return input.values_at("question_id", "answer").compact if %w[approve answer].include?(command)
        return input.values_at("question_id", "note").compact if command == "request_changes"
        return [] unless EDITS.include?(command)
        input["text"] ? ["text", input["text"]] : input.values_at("node_type", "before")
      end

      # Edits are validated by Workflows::Edit under the coordinator lock, so
      # they are admitted while a writer holds the run, and they are checked
      # against the workflow revision (expected_revision), not the journal revision.
      # Declining changes follows the approve rules.
      def admit(run, command:, input:)
        run.reload!
        return refuse_edit!(run) if EDITS.include?(command)
        run.expect!(input["revision"])
        command = "approve" if command == "request_changes"
        raise Refusal, "unavailable" unless available(run, snapshot: graph_of(run)).include?(command)
      end

      def refuse_edit!(run)
        raise Refusal, "unavailable" if run.cancel_requested? || !compatible?(run)
      end

      def graph_of(run)
        view = run.coordinator.recorded_view
        GraphView.new(run).snapshot(view).merge("publication" => view["publication"])
      end
    end
  end
end
