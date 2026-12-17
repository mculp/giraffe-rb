# frozen_string_literal: true

require_relative "contract"
require_relative "graph_rules"
require_relative "option_validation"
require_relative "project_presets"
require_relative "tool_validation"

module Giraffe
  module Workflows
    # Errors are suitable for the editor. Never interpolate untrusted input
    # or a configured command into a validation message.
    class Validation
      OPTIONS = %w[prompt model budget].freeze
      COMMON = %w[id kind name before after].freeze
      FIELDS = {"approval" => ["prompt"], "question" => ["prompt"], "review" => OPTIONS, "check" => ["check"],
                "tool" => %w[tool inputs], "custom" => ["prompt"]}.freeze
      TEMPLATE_KEYS = %w[id name scope parent version finish nodes settings edges removed loops skips project_mode].freeze

      def initialize(config) = @config = config

      # `merged: true` marks a form with its parent already combined in, so its graph is always judged.
      def template!(form, merged: false)
        fields!(form, allowed: TEMPLATE_KEYS)
        validate_body!(form, author: !merged)
      end

      # The single graph entry point: the editor (Library#validate and #save, through Compiler) and launch
      # (Admission and Progress#assert_ready!) both end up here, so they cannot disagree. What an author wrote for
      # an inheriting workflow refers to the parent's nodes, so its graph is judged once the parent is merged in.
      def graph!(form, author: false)
        raise Invalid, "Choose a valid stopping point." unless Contract::GOALS.key?(form["finish"])
        details!(form, graph: !author || form["parent"] == "default")
      end

      # A pinned snapshot carries derived keys; judge only the part an author could have written.
      def plan!(plan)
        raise Invalid, "Invalid workflow snapshot." unless plan.is_a?(Hash)
        # Plans pinned before the stopping point was recorded ran to the end of delivery.
        form = {"finish" => "DONE", "nodes" => [], "settings" => {}}.merge(plan.slice(*TEMPLATE_KEYS))
        fields!(form, allowed: TEMPLATE_KEYS)
        graph!(form)
      end

      def details!(form, graph: true)
        ProjectPresets.validate_mode!(form)
        nodes!(form["nodes"], stages: Contract.stages(form.fetch("finish")))
        settings!(form["settings"], stages: Contract.stages(form.fetch("finish")))
        GraphRules.check!(form) if graph
      end

      private

      attr_reader :config, :nodes

      def fields!(data, allowed:) = (raise Invalid, "Unexpected workflow fields." unless data.is_a?(Hash) && (data.keys - allowed).empty?)

      def validate_body!(form, author:)
        identity!(form)
        graph!(form, author: author)
      end

      def identity!(form)
        ids = form.values_at("id", "parent")
        raise Invalid, "Invalid template ID." unless ids.all? { |id| id.is_a?(String) && Contract::TEMPLATE_ID.match?(id) }
        raise Invalid, "Invalid template revision." unless form["version"].is_a?(Integer) && form["version"] >= 0
        raise Invalid, "Select a workflow scope." unless Contract::SCOPES.include?(form["scope"])
        validate_name_and_size!(form)
      end

      def validate_name_and_size!(form)
        name!(form["name"])
        json = JSON.generate(form)
        raise Invalid, "Workflow exceeds 48 KB." if json.bytesize > 49_152
        raise Invalid, "Remove credentials from this workflow." if PrGraph::ContentScan.violation(form, json)
      end

      def nodes!(items, stages:)
        raise Invalid, "Use up to 24 additional nodes." unless items.is_a?(Array) && items.size <= Contract::MAX_NODES
        @nodes = items.select { |node| node.is_a?(Hash) }
        items.each { |node| node!(node, stages: stages) }
        ids = items.map { |node| node["id"] }
        raise Invalid, "Node IDs must be unique." unless ids.uniq == ids
      end

      def node!(node, stages:)
        raise Invalid, "Choose a known node type." unless node.is_a?(Hash) && FIELDS.key?(node["kind"])
        fields!(node, allowed: COMMON + FIELDS.fetch(node["kind"]))
        name!(node["name"])
        placement!(node, stages: stages)
        arguments!(node)
      end

      def placement!(node, stages:)
        raise Invalid, "Invalid node ID." unless node["id"].is_a?(String) && Contract::NODE_ID.match?(node["id"])
        allowed = Contract::BEFORE.fetch(node["kind"]) & stages
        raise Invalid, "Move this node to a supported step before the workflow ends." unless allowed.include?(node["before"])
        links = node["after"]
        raise Invalid, "Use unique dependencies." unless links.is_a?(Array) && links.uniq == links
      end

      def name!(name)
        raise Invalid, "Use a name of 1–64 characters on a single line." unless name.is_a?(String) &&
          name == name.strip && name.size.between?(1, 64) && !name.match?(/[[:cntrl:]]/)
      end

      def arguments!(node)
        return options!(node) if node["kind"] == "review"
        return ToolValidation.new(config: config, nodes: nodes || []).check!(node) if node["kind"] == "tool"
        return prompt!(node["prompt"]) unless node["kind"] == "check"
        raise Invalid, "Select a trusted repository check." unless Contract.checks(config).key?(node["check"])
      end

      def prompt!(text) = (raise Invalid, "Enter instructions of up to 2,000 characters." unless text.is_a?(String) && !text.strip.empty? && text.size <= 2000)

      def settings!(settings, stages:)
        raise Invalid, "Unexpected workflow fields." unless settings.is_a?(Hash)
        settings.each { |node, options| setting!(node: node, options: options, stages: stages) }
      end

      def setting!(node:, options:, stages:)
        raise Invalid, "This step cannot be customized." unless Contract::DECLARED_NODES.include?(node) && stages.include?(node)
        raise Invalid, "#{node}: settings must be a set of options." unless options.is_a?(Hash)
        options.each { |key, value| declared!(node: node, key: key, value: value) }
      end

      # A review node reuses the PLAN-style model declarations.
      def options!(data)
        prompt!(data["prompt"])
        %w[model budget].each { |key| declared!(node: "PLAN", key: key, value: data[key]) if data.key?(key) }
        declared!(node: "PLAN", key: "prompt", value: data["prompt"])
      end

      def declared!(node:, key:, value:)
        decl = Contract.declaration(node, key: key)
        raise Invalid, "#{node}: this step does not allow changing that option." unless decl
        message = OptionValidation.error(config: config, limits: decl.limits, value: value)
        raise Invalid, "#{node} #{key}: #{message}" if message
      end
    end
  end
end
