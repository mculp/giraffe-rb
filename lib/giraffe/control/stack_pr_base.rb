# frozen_string_literal: true

module Giraffe
  class Control
    # Recognizes the expected PR base of a child in a project's Project Stack workflow.
    module StackPrBase
      def self.allowed?(config, run:, saved:)
        parent = project_parent(config, run: run)
        return false unless parent && Workflows::Contract.project_mode(run.workflow) == "stack"
        parent.state.fetch("children", {}).values.any? { |record| stack_sibling?(config, run: run, saved: saved, record: record) }
      end

      def self.project_parent(config, run:)
        id = run.state["parent_run_id"]
        id && load_run(config, id: id)
      end

      def self.stack_sibling?(config, run:, saved:, record:)
        return false if record["child_run_id"] == run.id || !sibling_base?(config, base: saved["pr_base"], child_run_id: record["child_run_id"])
        load_run(config, id: record["child_run_id"])&.state&.dig("status") == "delivered"
      end

      def self.sibling_base?(config, base:, child_run_id:)
        [BranchName.for_run(child_run_id, prefix: config["branch_prefix"]), BranchName.legacy_for(child_run_id)].include?(base)
      end

      def self.load_run(config, id:)
        path = File.join(config["runs_dir"], id.to_s, "run.jsonl")
        File.file?(path) ? Run.load(path) : nil
      rescue Error
        nil
      end
    end
  end
end
