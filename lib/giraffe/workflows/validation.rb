# frozen_string_literal: true

require_relative "contract"
require_relative "option_validation"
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

      def initialize(config) = @config = config

      def template!(form)
        fields!(form, %w[id name scope parent version finish nodes settings project_mode])
        identity!(form)
        validate_size!(form)
        raise Invalid, "Choose a valid stopping point." unless Contract::GOALS.key?(form["finish"])
        details!(form)
      end

      def project_mode!(form)
        mode = form["project_mode"]
        return if mode.nil?
        raise Invalid, "Choose a valid project mode." unless Contract::PROJECT_MODES.include?(mode)
        raise Invalid, "Project workflows must finish with delivery." unless form["finish"] == "DONE"
      end

      def details!(form)
        project_mode!(form)
        nodes!(form["nodes"], Contract.stages(form.fetch("finish")))
        settings!(form["settings"], Contract.stages(form.fetch("finish")))
      end

      private

      def fields!(data, allowed)
        raise Invalid, "Unexpected workflow fields." unless data.is_a?(Hash) && (data.keys - allowed).empty?
      end

      def identity!(form)
        ids = form.values_at("id", "parent")
        raise Invalid, "Invalid template ID." unless ids.all? { |id| id.is_a?(String) && Contract::TEMPLATE_ID.match?(id) }
        raise Invalid, "Invalid template revision." unless form["version"].is_a?(Integer) && form["version"] >= 0
        raise Invalid, "Select a workflow scope." unless Contract::SCOPES.include?(form["scope"])
        name!(form["name"])
      end

      def validate_size!(form)
        json = JSON.generate(form)
        raise Invalid, "Workflow exceeds 48 KB." if json.bytesize > 49_152
        raise Invalid, "Remove credentials from this workflow." if PrGraph::ContentScan.violation(form, json)
      end

      def nodes!(nodes, stages)
        raise Invalid, "Use up to 24 additional nodes." unless nodes.is_a?(Array) && nodes.size <= Contract::MAX_NODES
        @nodes = nodes.select { |node| node.is_a?(Hash) }
        nodes.each { |node| node!(node, stages) }
        ids = nodes.map { |node| node["id"] }
        raise Invalid, "Node IDs must be unique." unless ids.uniq == ids
      end

      def node!(node, stages)
        raise Invalid, "Choose a known node type." unless node.is_a?(Hash) && FIELDS.key?(node["kind"])
        fields!(node, COMMON + FIELDS.fetch(node["kind"]))
        name!(node["name"])
        placement!(node, stages)
        arguments!(node)
      end

      def placement!(node, stages)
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
        return ToolValidation.new(@config, @nodes || []).check!(node) if node["kind"] == "tool"
        return prompt!(node["prompt"]) unless node["kind"] == "check"
        raise Invalid, "Select a trusted repository check." unless Contract.checks(@config).key?(node["check"])
      end

      def prompt!(text)
        raise Invalid, "Enter instructions of up to 2,000 characters." unless text.is_a?(String) && !text.strip.empty? && text.size <= 2000
      end

      def settings!(settings, stages)
        raise Invalid, "Unexpected workflow fields." unless settings.is_a?(Hash)
        settings.each { |node, options| setting!(node, options, stages) }
      end

      def setting!(node, options, stages)
        raise Invalid, "This step cannot be customized." unless Contract::DECLARED_NODES.include?(node) && stages.include?(node)
        raise Invalid, "#{node}: settings must be a set of options." unless options.is_a?(Hash)
        options.each { |key, value| declared!(node, key, value) }
      end

      # A review node reuses the PLAN-style model declarations.
      def options!(data)
        prompt!(data["prompt"])
        %w[model budget].each { |key| declared!("PLAN", key, data[key]) if data.key?(key) }
        declared!("PLAN", "prompt", data["prompt"])
      end

      def declared!(node, key, value)
        decl = Contract.declaration(node, key)
        raise Invalid, "#{node}: this step does not allow changing that option." unless decl
        message = OptionValidation.error(@config, decl.limits, value)
        raise Invalid, "#{node} #{key}: #{message}" if message
      end
    end
  end
end
