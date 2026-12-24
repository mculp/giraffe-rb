# frozen_string_literal: true

require "digest"
require "json"
require_relative "../shapes"

module Giraffe
  module Backends
    # The kinds a run is stored under, each named by the digest of its schema and pinned when the run starts. A run
    # pinned to an earlier set of shapes keeps to it, so the store has to know which set that was.
    module KindMap
      MISMATCH = "run uses different contracts; resume it with its pinned Giraffe release"
      OPTIONS = %i[activity extras added_nodes].freeze
      # Every set of shapes a run may be pinned to, the current one first.
      VARIANTS = [true, false].repeated_permutation(OPTIONS.size).map { |values| OPTIONS.zip(values).to_h.freeze }.freeze

      def self.current(shapes = PrGraph::Shapes.build)
        shapes.to_h { |kind, schema| [kind, "#{kind}-#{Digest::SHA256.hexdigest(JSON.generate(schema))[0, 16]}"] }
      end

      # The options Shapes.build takes to give the shapes +stored+ names, or nil when this release never made them.
      def self.variant(stored) = VARIANTS.find { |options| map(options) == stored }
      def self.compatible?(stored) = !variant(stored).nil?
      def self.previous_event_kind = map(VARIANTS.first.merge(activity: false)).fetch(PrGraph::Shapes::EVENT_LOG)

      def self.map(options) = current(PrGraph::Shapes.build(**options))
      private_class_method :map
    end
  end
end
