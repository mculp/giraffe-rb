# frozen_string_literal: true

require "digest"
require "json"
require_relative "../shapes"

module Giraffe
  module Backends
    module KindMap
      MISMATCH = "run uses different contracts; resume it with its pinned Giraffe release"
      EXTRAS = [PrGraph::Shapes::TOOL_OUTPUT, PrGraph::Shapes::CALL_LOG].freeze
      Comparison = Data.define(:stored, :current)

      def self.current(shapes = PrGraph::Shapes.build)
        shapes.to_h { |kind, schema| [kind, "#{kind}-#{Digest::SHA256.hexdigest(JSON.generate(schema))[0, 16]}"] }
      end

      def self.compatible?(stored, *maps)
        comparison = comparison(stored, maps: maps)
        accepted(comparison).include?(comparison.stored)
      end

      def self.pre_activity?(stored, *maps)
        comparison = comparison(stored, maps: maps)
        [comparison.current, comparison.current.except(*EXTRAS)].any? do |base|
          comparison.stored == base.merge(PrGraph::Shapes::EVENT_LOG => previous_event_kind)
        end
      end

      def self.pre_extras?(stored, *maps)
        comparison = comparison(stored, maps: maps)
        EXTRAS.none? { |kind| comparison.stored.key?(kind) } && accepted(comparison).include?(comparison.stored)
      end

      def self.comparison(stored, maps:) = Comparison.new(stored, *maps.empty? ? [current] : maps)
      private_class_method :comparison

      def self.accepted(comparison)
        without_extras = comparison.current.except(*EXTRAS)
        [comparison.current, without_extras,
         comparison.current.merge(PrGraph::Shapes::EVENT_LOG => previous_event_kind),
         without_extras.merge(PrGraph::Shapes::EVENT_LOG => previous_event_kind)]
      end
      private_class_method :accepted

      def self.previous_event_kind
        @previous_event_kind ||= current(PrGraph::Shapes.build(activity: false, extras: false)).fetch(PrGraph::Shapes::EVENT_LOG)
      end
    end
  end
end
