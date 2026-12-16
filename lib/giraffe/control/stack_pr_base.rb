# frozen_string_literal: true

module Giraffe
  class Control
    # Recognizes the expected PR base of a child in a project's Project Stack workflow.
    module StackPrBase
      def self.allowed?(config, run, saved)
        parent = project_parent(config, run)
        return false unless parent && Workflows::Contract.project_mode(run.workflow) == "stack"
        parent.state.fetch("children", {}).values.any? { |record| stack_sibling?(config, run, saved, record) }
      end

      def self.project_parent(config, run)
        id = run.state["parent_run_id"]
        id && parent_run(config, id)
      end

      def self.parent_run(config, id)
        path = File.join(config["runs_dir"], id.to_s, "run.jsonl")
        File.file?(path) ? Run.load(path) : nil
      rescue Error
        nil
      end

      def self.stack_sibling?(config, run, saved, record)
        return false if record["child_run_id"] == run.id || saved["pr_base"] != "codex/giraffe-#{record['child_run_id']}"
        child = load_child_run(config, record["child_run_id"])
        child&.state&.dig("status") == "delivered"
      end

      def self.load_child_run(config, id)
        path = File.join(config["runs_dir"], id.to_s, "run.jsonl")
        File.file?(path) ? Run.load(path) : nil
      rescue Error
        nil
      end
    end
  end
end
