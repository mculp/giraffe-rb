# frozen_string_literal: true

require_relative "../../lib/giraffe/harness"

# Adds a node type for the length of a block, the way a new file in node_types/ adds one for good.
module ScratchNodeType
  NAME = :Scratch

  private

  # +call+ is what the type does with its gate; the rest are answers to the questions NodeType lists.
  def with_node_type(call:, **answers)
    registered { |types| types.const_set(NAME, node_type(answers, action: call)) }
    yield
  ensure
    registered { |types| types.send(:remove_const, NAME) }
  end

  # The registry is read from the constants once, so a changed set needs it read again.
  def registered
    yield Giraffe::Workflows::NodeTypes
    Giraffe::Workflows::NodeTypes.instance_variable_set(:@registry, nil)
  end

  def node_type(answers, action:)
    Class.new do
      include Giraffe::Workflows::NodeType
      {kind: "scratch", label: "Scratch", can: "Does what the test says."}.merge(answers).each { |name, value| define_method(name) { value } }
      define_method(:call) { |gate| action.call(gate) }
    end
  end
end
