# frozen_string_literal: true

require "set"

module PrGraph
  # Reads the run's pinned workflow graph (optional skips/removals, extra cross-stage edges, and loop exit conditions)
  # from the sibling state journal. Fails closed if an existing journal cannot be read.
  module PinnedGraph
    module_function

    def with_cache
      return yield if Thread.current[:pr_graph_pinned_cache]
      run_with_cache { yield }
    end

    def run_with_cache
      Thread.current[:pr_graph_pinned_cache] = {}
      yield
    ensure
      Thread.current[:pr_graph_pinned_cache] = nil
    end

    def state_for(execution_path, run_id)
      return nil unless (journal = journal_for(execution_path))
      cached_state(journal, run_id) { load_state(journal, run_id) }
    end

    def cached_state(journal, run_id)
      cache = Thread.current[:pr_graph_pinned_cache]
      return yield unless cache
      key = [journal, run_id]
      cache.key?(key) ? cache[key] : (cache[key] = yield)
    end

    def load_state(journal, run_id)
      require_relative "../lib/giraffe/workflows/admission"
      Giraffe::Workflows::Admission.latest(journal, run_id)
    rescue StandardError => e
      raise ContractError, "cannot read the pinned workflow journal (#{e.class})"
    end

    def journal_for(execution_path)
      journal = execution_path.to_s.sub(/\.jsonl\z/, ".state.jsonl")
      journal if journal != execution_path.to_s && File.file?(journal)
    end

    def plan_for(execution_path, run_id) = state_for(execution_path, run_id)&.dig("config", "workflow_snapshot")

    def skipped?(plan, node)
      return false unless plan.is_a?(Hash) && Giraffe::Workflows::Contract::OPTIONAL_STAGES.include?(node)
      Array(plan["removed"]).include?(node) || Array(plan["skips"]).any? { |s| s.is_a?(Hash) && s["node"] == node }
    end

    def dependencies(node, base_deps, plan, core_nodes)
      resolve_deps(node, {base: base_deps, plan: plan, core: core_nodes}, Set.new)
    end

    def resolve_deps(node, cfg, seen)
      return [] unless seen.add?(node)
      raw = (cfg[:base].fetch(node, []) | core_inputs(cfg[:plan], node, cfg[:core])).uniq
      raw.flat_map { |dep| skipped?(cfg[:plan], dep) ? resolve_deps(dep, cfg, seen) : [dep] }.uniq
    end

    def core_inputs(plan, id, core_nodes, seen = Set.new)
      deps = plan.is_a?(Hash) && plan.dig("dependencies", id)
      return [] unless deps.is_a?(Array) && seen.add?(id)
      deps.flat_map { |dep| core_nodes.include?(dep) ? [dep] : core_inputs(plan, dep, core_nodes, seen) }.uniq
    end

    def loop_exit_holds?(exit_condition, context)
      return context[:findings].to_i <= 0 if exit_condition == "no_open_findings"
      return passed_on_candidate?(context[:node], context[:state], context[:candidate]) if %w[trigger_passes checks_pass].include?(exit_condition)
      return approved_on_candidate?(context) if exit_condition == "approval_granted"
      raise ContractError, "unknown loop exit condition #{exit_condition.inspect}"
    end

    def passed_on_candidate?(node, state, candidate)
      state.fetch("attempts").any? do |id, attempt|
        attempt["node"] == node && attempt["state"] == "closed" &&
          attempt_candidate?(state, id, candidate) && attempt_passed?(state, id)
      end
    end

    def attempt_candidate?(state, attempt_id, candidate)
      state.fetch("artifacts").any? { |a| a["attempt_id"] == attempt_id && a["status"] == "current" && a["candidate_sha"] == candidate }
    end

    def attempt_passed?(state, attempt_id)
      outcomes = state.fetch("outcomes").fetch(attempt_id, [])
      outcomes.any? && outcomes.all? { |row| row["pass"] == true }
    end

    def approved_on_candidate?(context)
      run_state = state_for(context[:execution_path], context[:run_id])
      return false unless run_state
      approval_nodes(run_state.dig("config", "workflow_snapshot"), context[:node]).any? do |node|
        approved_record?(run_state.dig("runtime", "workflow_progress", node["id"]), context[:candidate])
      end
    end

    def approval_nodes(plan, trigger)
      return [] unless plan.is_a?(Hash)
      Array(plan["nodes"]).select { |n| n.is_a?(Hash) && n["kind"] == "approval" && at_or_after?(plan, trigger, n["before"]) }
    end

    def at_or_after?(plan, trigger, stage, seen = Set.new)
      return true if stage == trigger
      return false unless seen.add?(stage)
      Array(plan.dig("dependencies", stage)).any? { |dep| at_or_after?(plan, trigger, dep, seen) }
    end

    def approved_record?(record, candidate)
      record.is_a?(Hash) && record["status"] == "completed" &&
        !record["approved_at"].to_s.empty? && record["candidate_sha"] == candidate
    end
  end
end
