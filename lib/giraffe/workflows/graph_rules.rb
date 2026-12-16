# frozen_string_literal: true

require_relative "contract"
require_relative "graph"
require_relative "loop_rules"

module Giraffe
  module Workflows
    # The rules for the graph an author draws: connections, removals, skips and repair loops. The editor and launch
    # both end here, so they cannot disagree. Nothing may bypass a stage that supplies required evidence.
    class GraphRules
      # Stages that supply evidence some later stage demands a pass for, plus mutating stages that are not optional.
      def self.required_stages
        policy = Contract::POLICY.fetch("nodes")
        gated = policy.values.flat_map { |n| n["inputs"].select { |i| i["pass_required"] }.map { |i| i["family"] } }
        producers = policy.select { |_, n| n["outputs"].any? { |o| gated.include?(o["family"]) } }.keys
        (producers | (policy.select { |_, n| n["mutation_guard"] }.keys - Contract::OPTIONAL_STAGES)) & Contract::STAGES
      end

      # What an author may remove or skip: optional, and not a supplier of required evidence.
      def self.skippable_stages = Contract::OPTIONAL_STAGES - required_stages

      def self.skippable!(id)
        return if skippable_stages.include?(id)
        raise Invalid, "Only optional stages can be removed or skipped." unless Contract::STAGES.include?(id)
        kind = required_stages.include?(id) ? "is required for evidence, approval or change authority" : "is not optional"
        raise Invalid.at("#{id} #{kind} and cannot be removed or skipped.", location: Invalid.stage(id))
      end

      def self.check!(form) = new(form).check!

      def initialize(form)
        @form = form
      end

      def check!
        shape!
        graph = Graph.new(form)
        required_paths!(graph)
        LoopRules.new(form: form, graph: graph).check!
        skips!(graph)
      end

      private

      attr_reader :form

      def shape!
        edges = form.fetch("edges", [])
        raise Invalid, "Use up to #{Contract::MAX_EDGES} connections." unless edges.is_a?(Array) && edges.size <= Contract::MAX_EDGES
        edges.each { |edge| edge!(edge) }
        raise Invalid, "Use unique connections." unless edges.uniq == edges
        removed!(form.fetch("removed", []))
      end

      def edge!(edge)
        Contract.fields!(edge, allowed: %w[from to])
        raise Invalid, "Each connection needs a source and a target step." unless edge.values_at("from", "to").all?(String)
      end

      def removed!(removed)
        raise Invalid, "Remove each skipped stage only once." unless removed.is_a?(Array) && removed.uniq == removed
        raise Invalid, "Skip only stages by name." unless removed.all?(String)
        removed.each { |id| self.class.skippable!(id) }
      end

      # A skip is declared in the workflow: an optional stage that stays in the graph, with the reason it is stepped over.
      def skips!(graph)
        skips = form.fetch("skips", [])
        limit = self.class.skippable_stages.size
        raise Invalid, "Use up to #{limit} skips." unless skips.is_a?(Array) && skips.size <= limit
        skips.each { |entry| skip!(entry, graph: graph) }
        raise Invalid, "Skip each stage only once." unless skips.map { |entry| entry["node"] }.uniq.size == skips.size
      end

      def skip!(entry, graph:)
        id = skip_target!(entry, graph: graph)
        return if Contract.line?(entry["reason"])
        raise Invalid.at("Skipping #{id} needs a reason of up to 200 characters on a single line.", location: Invalid.stage(id))
      end

      def skip_name!(entry)
        Contract.fields!(entry, allowed: %w[node reason])
        raise Invalid, "A skip needs a stage name." unless entry["node"].is_a?(String)
        entry["node"]
      end

      def skip_target!(entry, graph:)
        id = skip_name!(entry)
        self.class.skippable!(id)
        return id if graph.steps.include?(id)
        raise Invalid.at("#{id} is not in this workflow, so it cannot be skipped.", location: Invalid.stage(id))
      end

      # No edit may let a stage run without a stage it originally waited for, if that stage is required.
      def required_paths!(graph)
        base = Graph.new(form.merge("edges" => [], "removed" => []))
        self.class.required_stages.each { |req| required!(base: base, graph: graph, req: req) if base.steps.include?(req) }
      end

      def required!(base:, graph:, req:)
        raise Invalid.at("#{req} is required and cannot be removed or skipped.", location: Invalid.stage(req)) unless graph.steps.include?(req)
        base.steps.each { |stage| bypass!(base: base, graph: graph, stage: stage, req: req) }
      end

      def bypass!(base:, graph:, stage:, req:)
        return unless graph.steps.include?(stage) && base.ancestors(stage).include?(req)
        return if graph.ancestors(stage).include?(req)
        raise Invalid.at("#{stage} would run without #{req}, which is required.", location: Invalid.stage(stage))
      end
    end
  end
end
