# frozen_string_literal: true

require_relative "node_type"

module Giraffe
  module Workflows
    # Every kind of node a workflow may hold. A type is a class in node_types/ that includes NodeType, and that file
    # is all it takes to add one: validation, placement, the catalog, repair edges, staleness and execution all ask
    # here. A core stage answers the same questions through NodeTypes::Stage.
    module NodeTypes
      def self.all = registry.values
      def self.kinds = registry.keys
      def self.known?(kind) = registry.key?(kind)
      def self.fetch(kind) = registry.fetch(kind) { raise Invalid, "Unknown workflow node." }
      def self.blocking?(kind) = known?(kind) && fetch(kind).blocking?
      def self.placements = registry.transform_values(&:placement)
      def self.stage(id) = Stage.new(id)

      # What an editor needs to offer a type it has never heard of.
      def self.entries = all.map { |type| {"kind" => type.kind, "label" => type.label, "can" => type.can, "fields" => type.fields} }

      # The type of a core stage or of one of the added +nodes+, or nil when the workflow holds no such node.
      def self.resolve(id, nodes:)
        return stage(id) if Contract::STAGES.include?(id)
        node = Array(nodes).find { |row| row.is_a?(Hash) && row["id"] == id }
        registry[node["kind"]] if node
      end

      # The version of each type a plan uses. A plan that carries these was pinned by an engine that gives every added
      # node a coordinator attempt; one that does not is replayed by the rules it was pinned under.
      def self.versions(nodes)
        nodes.map { |node| node["kind"] }.uniq.sort.to_h { |kind| [kind, fetch(kind).version] }
      end

      # A changed type refuses only the plans that use it.
      def self.supports?(pinned)
        return true if pinned.nil?
        pinned.is_a?(Hash) && pinned.all? { |kind, version| known?(kind) && fetch(kind).version == version }
      end

      def self.registry
        @registry ||= constants.map { |name| const_get(name, false) }.select { |type| type.is_a?(Class) && type.include?(NodeType) && type != Stage }
                               .map(&:new).sort_by { |type| [type.rank, type.kind] }.to_h { |type| [type.kind, type] }
      end
      private_class_method :registry
    end
  end
end

Dir[File.join(__dir__, "node_types", "*.rb")].sort.each { |file| require file }
