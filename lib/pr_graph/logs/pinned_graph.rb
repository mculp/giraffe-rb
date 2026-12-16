# frozen_string_literal: true

require "set"
require_relative "errors"

module PrGraph
  module Logs
    class PinnedJournal
      Key = Data.define(:path, :run_id)
      CACHE = :pr_graph_pinned_cache

      def with_cache(&block)
        return yield if Thread.current[CACHE]
        run_with_cache(&block)
      end

      def state(key)
        path = journal_for(key.path)
        return unless path

        journal = key.with(path: path)
        cached_state(journal) { load_state(journal) }
      end

      private

      def run_with_cache
        Thread.current[CACHE] = {}
        yield
      ensure
        Thread.current[CACHE] = nil
      end

      def cached_state(key)
        cache = Thread.current[CACHE]
        return yield unless cache
        cache.fetch([key.path, key.run_id]) { cache[[key.path, key.run_id]] = yield }
      end

      def load_state(key)
        require_relative "../../giraffe/workflows/admission"
        Giraffe::Workflows::Admission.latest(key.path, id: key.run_id)
      rescue StandardError => error
        raise ContractError, "cannot read the pinned workflow journal (#{error.class})"
      end

      def journal_for(execution_path)
        path = execution_path.to_s.sub(/\.jsonl\z/, ".state.jsonl")
        path if path != execution_path.to_s && File.file?(path)
      end
    end

    class PinnedDependencies
      def initialize(plan, core: [], base: {})
        @plan, @core, @base = plan, core, base
      end

      def resolve(node, seen: Set.new)
        return [] unless seen.add?(node)
        deps = base.fetch(node, []) | core_inputs(node)
        deps.flat_map { |dep| skipped?(dep) ? resolve(dep, seen: seen) : [dep] }.uniq
      end

      def core_inputs(node, seen: Set.new)
        deps = plan.is_a?(Hash) && plan.dig("dependencies", node)
        return [] unless deps.is_a?(Array) && seen.add?(node)
        deps.flat_map { |dep| core.include?(dep) ? [dep] : core_inputs(dep, seen: seen) }.uniq
      end

      def skipped?(node)
        return false unless plan.is_a?(Hash) && Giraffe::Workflows::Contract::OPTIONAL_STAGES.include?(node)
        removed?(node) || Array(plan["skips"]).any? { |entry| entry.is_a?(Hash) && entry["node"] == node }
      end

      # A removal past the ending stays pinned for promotion but wires nothing yet, so a shorter run still sees
      # the stage after its ending and can finish.
      def removed?(node)
        Array(plan["removed"]).include?(node) && Giraffe::Workflows::Contract.stages(plan.fetch("finish", "DONE")).include?(node)
      end

      def approval_nodes(trigger)
        return [] unless plan.is_a?(Hash)
        Array(plan["nodes"]).select { |node| approval_at_or_after?(node, trigger: trigger) }
      end

      def at_or_after?(stage, trigger:, seen: Set.new)
        return true if stage == trigger
        return false unless seen.add?(stage)
        Array(plan.dig("dependencies", stage)).any? { |dep| at_or_after?(dep, trigger: trigger, seen: seen) }
      end

      private

      attr_reader :plan, :core, :base

      def approval_at_or_after?(node, trigger:)
        node.is_a?(Hash) && node["kind"] == "approval" && at_or_after?(node["before"], trigger: trigger)
      end
    end

    class LoopExit
      Candidate = Data.define(:node, :state, :sha)

      def initialize(context, journal: PinnedJournal.new)
        @context, @journal = context, journal
      end

      def holds?(condition)
        return context[:findings].to_i <= 0 if condition == "no_open_findings"
        return self.class.passed?(Candidate.new(*context.values_at(:node, :state, :candidate))) if %w[trigger_passes checks_pass].include?(condition)
        return approved? if condition == "approval_granted"
        raise ContractError, "unknown loop exit condition #{condition.inspect}"
      end

      def approved?
        run_state = journal.state(PinnedJournal::Key.new(*context.values_at(:execution_path, :run_id)))
        return false unless run_state
        plan = PinnedDependencies.new(run_state.dig("config", "workflow_snapshot"))
        plan.approval_nodes(context[:node]).any? { |node| approved_node?(node, state: run_state) }
      end

      def self.passed?(candidate)
        candidate.state.fetch("attempts").any? do |id, attempt|
          attempt["node"] == candidate.node && attempt["state"] == "closed" &&
            attempt_candidate?(candidate.state, id: id, sha: candidate.sha) && attempt_passed?(candidate.state, id: id)
        end
      end

      def self.attempt_candidate?(state, id:, sha:)
        state.fetch("artifacts").any? { |row| row["attempt_id"] == id && row["status"] == "current" && row["candidate_sha"] == sha }
      end

      def self.attempt_passed?(state, id:)
        outcomes = state.fetch("outcomes").fetch(id, [])
        outcomes.any? && outcomes.all? { |row| row["pass"] == true }
      end

      def self.approved_record?(record, sha:)
        record.is_a?(Hash) && record["status"] == "completed" &&
          !record["approved_at"].to_s.empty? && record["candidate_sha"] == sha
      end

      private

      attr_reader :context, :journal

      def approved_node?(node, state:)
        record = state.dig("runtime", "workflow_progress", node["id"])
        self.class.approved_record?(record, sha: context[:candidate])
      end
    end
  end

  module PinnedGraph
    DependencyInput = Data.define(:node, :base, :plan, :core)
    PlanNode = Data.define(:plan, :node)
    PlanWalk = Data.define(:plan, :id, :core, :seen)
    StageWalk = Data.define(:plan, :trigger, :stage, :seen)
    ExitInput = Data.define(:condition, :context)
    AttemptInput = Data.define(:state, :id, :sha)
    AttemptKey = Data.define(:state, :id)
    DependencyWalk = Data.define(:config, :seen)
    ApprovalInput = Data.define(:record, :sha)

    module_function

    def with_cache(&block) = journal.with_cache(&block)
    def state_for(*key) = journal.state(Logs::PinnedJournal::Key.new(*key))
    def plan_for(*key) = state_for(*key)&.dig("config", "workflow_snapshot")

    def skipped?(*args)
      input = PlanNode.new(*args)
      Logs::PinnedDependencies.new(input.plan).skipped?(input.node)
    end

    def dependencies(*args)
      input = DependencyInput.new(*args)
      Logs::PinnedDependencies.new(input.plan, core: input.core, base: input.base).resolve(input.node)
    end

    def resolve_deps(node, *args)
      input = DependencyWalk.new(*args)
      config = input.config
      Logs::PinnedDependencies.new(config[:plan], core: config[:core], base: config[:base]).resolve(node, seen: input.seen)
    end

    def core_inputs(*args)
      args << Set.new if args.size == 3
      input = PlanWalk.new(*args)
      Logs::PinnedDependencies.new(input.plan, core: input.core).core_inputs(input.id, seen: input.seen)
    end

    def loop_exit_holds?(*args)
      input = ExitInput.new(*args)
      Logs::LoopExit.new(input.context).holds?(input.condition)
    end

    def passed_on_candidate?(*args) = Logs::LoopExit.passed?(Logs::LoopExit::Candidate.new(*args))

    def attempt_candidate?(*args)
      input = AttemptInput.new(*args)
      Logs::LoopExit.attempt_candidate?(input.state, id: input.id, sha: input.sha)
    end

    def attempt_passed?(*args)
      input = AttemptKey.new(*args)
      Logs::LoopExit.attempt_passed?(input.state, id: input.id)
    end

    def approved_on_candidate?(context) = Logs::LoopExit.new(context).approved?

    def approval_nodes(*args)
      input = PlanNode.new(*args)
      Logs::PinnedDependencies.new(input.plan).approval_nodes(input.node)
    end

    def at_or_after?(*args)
      args << Set.new if args.size == 3
      input = StageWalk.new(*args)
      Logs::PinnedDependencies.new(input.plan).at_or_after?(input.stage, trigger: input.trigger, seen: input.seen)
    end

    def approved_record?(*args)
      input = ApprovalInput.new(*args)
      Logs::LoopExit.approved_record?(input.record, sha: input.sha)
    end

    def journal = Logs::PinnedJournal.new
    private_class_method :journal
  end
end
