# frozen_string_literal: true

require_relative "contract"

module Giraffe
  module Workflows
    # What a child workflow inherits of its parent's graph: connections, removals, skips and repair loops. A child
    # may add to them. It may not delete an inherited stage or loop, reroute or reword a loop, or raise its budget.
    module InheritedGraph
      module_function

      def call(form, parent, stages)
        merged = %w[edges removed].to_h { |key| [key, combine(parent.fetch(key, []), form.fetch(key, []))] }
        check_inherited_stages!(form, parent)
        merged.merge("loops" => loops(form, parent, stages), "skips" => skips(form, parent, stages)).reject { |_, value| value.empty? }
      end

      def check_inherited_stages!(form, parent)
        kept = form.fetch("removed", []).find { |id| kept?(parent, id) }
        raise Invalid, "#{kept} is inherited from the parent workflow and cannot be removed." if kept
        skipped = form.fetch("skips", []).find { |entry| entry.is_a?(Hash) && kept?(parent, entry["node"]) && !parent_skipped?(parent, entry["node"]) }
        raise Invalid, "#{skipped["node"]} is inherited from the parent workflow and cannot be skipped." if skipped
      end

      def parent_skipped?(parent, id) = parent.fetch("skips", []).any? { |entry| entry["node"] == id }

      # Drops only what the author restated from the parent; repeats inside the author's own list survive.
      def combine(inherited, own)
        return inherited + own unless own.is_a?(Array)
        inherited + own.reject { |entry| inherited.include?(entry) }
      end

      # The built-in default carries every optional stage, so a child may drop those. A stage that a broader
      # project or repository workflow chose to keep is part of that workflow's policy and stays.
      def kept?(parent, id) = parent.fetch("lineage", []).any? && parent.fetch("steps", []).include?(id)

      def loops(form, parent, stages)
        merge_loops(parent.fetch("loops", []).select { |entry| stages.include?(entry["trigger"]) }, form.fetch("loops", []))
      end

      def skips(form, parent, stages)
        inherited = parent.fetch("skips", []).select { |entry| stages.include?(entry["node"]) }
        own = form.fetch("skips", [])
        return inherited + own unless own.is_a?(Array)
        # Only a restatement of an inherited skip is dropped; duplicates within the author's own list are kept
        # so the graph rules can refuse them exactly as they would for a workflow without a parent.
        names = inherited.map { |entry| entry["node"] }
        inherited + own.reject { |entry| entry.is_a?(Hash) && names.include?(entry["node"]) }
      end

      # An inherited loop is locked: a child may restate it with a budget that is no larger, never raise it,
      # retarget it, or change its exit condition.
      def merge_loops(inherited, own)
        by_trigger = inherited.to_h { |entry| [entry["trigger"], entry] }
        extra = own.reject { |entry| restate(by_trigger, entry) }
        by_trigger.values + extra
      end

      # True when the entry restated an inherited loop.
      def restate(by_trigger, entry)
        base = entry.is_a?(Hash) && by_trigger[entry["trigger"]]
        return false unless base
        raise Invalid, "#{entry["trigger"]} loop is inherited and cannot be rerouted or reworded." unless entry["target"] == base["target"] && entry["exit"] == base["exit"]
        by_trigger[entry["trigger"]] = lowered(entry, base)
        true
      end

      def lowered(entry, base)
        retries = entry["retries"]
        raise Invalid, "#{entry["trigger"]} loop cannot raise its inherited retry budget." if retries.is_a?(Integer) && retries > base["retries"]
        retries.is_a?(Integer) ? base.merge("retries" => retries) : base
      end
    end
  end
end
