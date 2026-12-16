# frozen_string_literal: true

require "prism"

module PrGraph
  module Cli
    # Runs one Minitest file, narrowed to the test method enclosing a line when the argument names one.
    # A missing, non-numeric or out-of-test line runs the whole file, so a run never silently executes zero tests.
    module RunMinitest
      CONTAINERS = [Prism::ProgramNode, Prism::StatementsNode, Prism::ModuleNode, Prism::ClassNode].freeze

      def self.call(argv) = exec(*command(argv.fetch(0)))

      # The Minitest name of the test whose syntax node holds the 1-based line, or nil.
      def self.test_name(source, line:)
        return nil unless line&.positive?
        parsed = Prism.parse(source)
        enclosing_test(parsed.value, line: line) if parsed.success?
      end

      def self.enclosing_test(node, line:)
        return nil unless node && contains_line?(node, line: line)
        return runnable_test_name(node) if node.is_a?(Prism::DefNode)
        return nil unless CONTAINERS.any? { |type| node.is_a?(type) }
        node.compact_child_nodes.lazy.filter_map { |child| enclosing_test(child, line: line) }.first
      end

      def self.contains_line?(node, line:)
        line.between?(node.location.start_line, node.location.end_line)
      end

      def self.runnable_test_name(node)
        return nil if node.receiver || node.parameters
        name = node.name.to_s
        name if name.start_with?("test_") && !name.end_with?("=")
      end

      def self.command(argument)
        path, line = argument.split(":", 2)
        number = Integer(line, 10, exception: false) if line
        name = number && test_name(File.read(path), line: number)
        name ? ["ruby", path, "-n", name] : ["ruby", path]
      end
    end
  end
end
