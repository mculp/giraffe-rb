# frozen_string_literal: true

module Giraffe
  class Config
    # Rewrites one pack layer's relative paths to absolute paths under the pack that declares them.
    class PackPaths
      def self.anchor(layer, root:) = new(root).anchor(layer)

      def initialize(root)
        @root = File.expand_path(root)
      end

      def anchor(layer)
        layer.to_h { |key, value| [key, anchor_value(key: key, value: value)] }
      end

      private

      attr_reader :root

      def anchor_value(key:, value:)
        return profile_list(value) if key == "instructions"
        return value unless value.is_a?(Hash)
        return value.transform_values { |list| profile_list(list) } if key == "skills"
        key == "workflow_tools" ? value.transform_values { |tool| tool_entry(tool) } : value
      end

      # Profile paths belong to the declaring pack even when missing, so a same-named child file never captures them.
      def profile_list(items)
        return items unless items.is_a?(Array)
        items.map { |item| relative?(item) ? File.expand_path(item, root) : item }
      end

      def tool_entry(tool)
        return tool unless tool.is_a?(Hash) && tool["argv"].is_a?(Array)
        tool.merge("argv" => tool["argv"].map { |arg| pack_file(arg) || arg })
      end

      # An argument may name a command, a flag, or a file in the target repository, so only files the pack ships move.
      def pack_file(arg)
        return unless relative?(arg) && !arg.start_with?("-") && !arg.include?("\0")
        candidate = File.expand_path(arg, root)
        candidate if candidate.start_with?(File.join(root, "")) && File.file?(candidate)
      end

      def relative?(item) = item.is_a?(String) && !item.strip.empty? && !item.start_with?("/", "~")
    end
  end
end
