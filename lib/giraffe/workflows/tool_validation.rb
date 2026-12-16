# frozen_string_literal: true

require_relative "contract"

module Giraffe
  module Workflows
    # The panel supplies a registered label and declared inputs, never argv, shell text, env or cwd.
    # Errors are suitable for the editor and never interpolate untrusted input.
    class ToolValidation
      BIND = "Bind each tool input to a value or a tool output."
      LINK = "Link to an output of an earlier tool step."

      def initialize(config:, nodes:)
        @config, @nodes = config, nodes
      end

      def check!(node)
        registered = Contract.tools(config)[node["tool"]]
        raise Invalid, "Select a registered tool." unless node["tool"].is_a?(String) && registered
        inputs = node["inputs"]
        raise Invalid, "Configure tool inputs as a map of declared input names." unless inputs.is_a?(Hash)
        inputs.each { |name, binding| input!(node, registered: registered, name: name, binding: binding) }
      end

      private

      attr_reader :config, :nodes

      def input!(node, registered:, name:, binding:)
        raise Invalid, "Use only inputs declared by the tool." unless Array(registered["inputs"]).include?(name)
        raise Invalid, BIND unless binding.is_a?(Hash) && binding.size == 1
        return value!(binding["value"]) if binding.key?("value")
        raise Invalid, BIND unless binding.key?("from")
        link!(node, from: binding["from"])
      end

      def value!(value)
        raise Invalid, "Enter an input value of up to 1,000 characters." unless value.is_a?(String) && value.size <= 1000 && !value.include?("\0")
      end

      def link!(node, from:)
        raise Invalid, LINK unless from.is_a?(Hash) && from.keys.sort == %w[node output] && from.values.all?(String)
        source = nodes.find { |other| other["id"] == from["node"] }
        raise Invalid, LINK unless source && source["kind"] == "tool" && source["id"] != node["id"]
        raise Invalid, "Link to an output the tool declares." unless outputs(source).include?(from["output"])
        raise Invalid, "Link to a tool step that runs earlier." unless earlier?(source, node: node)
      end

      def outputs(source) = Array(Contract.tools(config).dig(source["tool"], "outputs"))

      def earlier?(source, node:)
        a, b = [source, node].map { |row| Contract::STAGES.index(row["before"]) }
        return false unless a && b
        a < b || (a == b && Array(node["after"]).include?(source["id"]))
      end
    end
  end
end
