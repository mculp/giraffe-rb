# frozen_string_literal: true

require "digest"
require "json"
require_relative "../shapes"

module Giraffe
  module Backends
    module KindMap
      MISMATCH = "run uses different contracts; resume it with its pinned Giraffe release"
      Comparison = Data.define(:stored, :current)

      def self.current(shapes = PrGraph::Shapes.build)
        shapes.to_h { |kind, schema| [kind, "#{kind}-#{Digest::SHA256.hexdigest(JSON.generate(schema))[0, 16]}"] }
      end

      def self.pre_activity?(stored, *maps)
        comparison = Comparison.new(stored, *maps.empty? ? [current] : maps)
        comparison.stored == comparison.current.merge(PrGraph::Shapes::EVENT_LOG => previous_event_kind)
      end

      def self.previous_event_kind
        @previous_event_kind ||= current(PrGraph::Shapes.build(activity: false)).fetch(PrGraph::Shapes::EVENT_LOG)
      end
    end
  end
end
