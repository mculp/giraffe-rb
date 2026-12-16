# frozen_string_literal: true

require_relative "contract"
require_relative "graph"
require_relative "loop_rules"

module Giraffe
  module Workflows
    # The rules for the graph an author draws: connections, removals, skips and repair loops. The editor and launch
    # both end here, so they cannot disagree. Any stage but the ending may be removed or skipped; at run time a stage
    # no longer requires an input once every stage that produces it is removed or skipped.
    class GraphRules
      # What each stage reads from earlier stages, and which stages produce it, so the editor can list the requirements
      # a removal or skip drops.
      def self.requirements
        policy = Contract::POLICY.fetch("nodes").slice(*Contract::STAGES)
        producers = ->(family) { policy.select { |_, node| node["outputs"].any? { |o| o["family"] == family } }.keys }
        policy.flat_map do |stage, node|
          node["inputs"].map { |i| {"stage" => stage, "family" => i["family"], "pass_required" => i["pass_required"] == true, "producers" => producers.(i["family"])} }
        end
      end

      def self.check!(form) = new(form).check!

      def initialize(form)
        @form = form
      end

      def check!
        shape!
        graph = Graph.new(form)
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
        removed.each { |id| skippable!(id) }
      end

      def skippable!(id)
        raise Invalid, "Only workflow stages can be removed or skipped." unless Contract::OPTIONAL_STAGES.include?(id)
        return unless id == form["finish"]
        raise Invalid.at("#{id} is where this workflow ends. Choose another ending before removing or skipping it.", location: Invalid.stage(id))
      end

      # A skip is declared in the workflow: a stage that stays in the graph, with the reason it is stepped over.
      def skips!(graph)
        skips = form.fetch("skips", [])
        limit = Contract::OPTIONAL_STAGES.size
        raise Invalid, "Use up to #{limit} skips." unless skips.is_a?(Array) && skips.size <= limit
        skips.each { |entry| skip!(entry, graph: graph) }
        raise Invalid, "Skip each stage only once." unless skips.map { |entry| entry["node"] }.uniq.size == skips.size
      end

      def skip!(entry, graph:)
        id = skip_target!(entry, graph: graph)
        raise Invalid.at("Move the nodes placed before #{id} first.", location: Invalid.stage(id)) if form.fetch("nodes", []).any? { |node| node["before"] == id }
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
        skippable!(id)
        return id if graph.steps.include?(id)
        raise Invalid.at("#{id} is not in this workflow, so it cannot be skipped.", location: Invalid.stage(id))
      end
    end
  end
end
