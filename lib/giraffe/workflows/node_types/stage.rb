# frozen_string_literal: true

module Giraffe
  module Workflows
    module NodeTypes
      # A core stage as a node type. Its rules stay in the execution contract and the coordinator policy, which it
      # reads, so a stage and an added node can be asked the same things. No node may be declared with it.
      class Stage
        include NodeType

        attr_reader :kind

        def initialize(id) = @kind = id
        def label = kind.split("-").map { |word| word == "CI" ? word : word.capitalize }.join(" ")
        def can = "Core stage"
        def placement = []
        def fields = Contract.declarations(kind).map(&:key)
        def blocking? = Contract::GRAPH.fetch("legal_edges").include?([kind, "BUILD"]) && !Contract::DEPENDENCIES.fetch("BUILD").include?(kind)
      end
    end
  end
end
