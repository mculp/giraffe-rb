# frozen_string_literal: true

module Giraffe
  module Backends
    class TemperKinds
      attr_reader :pin

      def load_pin(map)
        @pin = map
        @variant = KindMap.variant(map) || raise(Temper::Error, KindMap::MISMATCH) if map
      end

      def pin_current = @pin = KindMap.current
      def holds?(kind) = pin.nil? || pin.key?(kind)
      def physical(kind) = pin ? pin.fetch(kind) : kind
      def schemas = PrGraph::Shapes.build(**variant)
      def encode(kind, content:) = legacy_event?(kind) ? LegacyActivity.encode(content) : content
      def decode(kind, content:) = legacy_event?(kind) ? LegacyActivity.decode(content) : content

      private

      def variant = @variant ||= KindMap::VARIANTS.first
      def legacy_event?(kind) = !variant[:activity] && kind == PrGraph::Shapes::EVENT_LOG
    end

    class TemperSchemas
      def initialize(calls, context:, kinds:)
        @calls, @context, @kinds = calls, context, kinds
      end

      def declare!
        held = calls.call("data-artifact", "schema", "list", "--context", context).to_h { |shape| [shape["kind"], shape] }
        kinds.schemas.each do |kind, schema|
          physical = kinds.physical(kind)
          declare(physical, schema: schema) unless current?(held[physical], schema: schema)
        end
      end

      private

      attr_reader :calls, :context, :kinds

      def declare(kind, schema:)
        calls.with_file(JSON.generate(schema)) do |path|
          calls.call("data-artifact", "schema", "declare", context, "--kind", kind, "--enforcement", "enforcing", "--content", "@#{path}")
        end
      end

      # A pinned kind's name already carries its schema digest.
      def current?(shape, schema:)
        return false unless shape && shape["enforcement"] == "enforcing"
        kinds.pin || calls.call("data-artifact", "schema", "show", shape.fetch("shape_id")).dig("schema", "title") == schema["title"]
      end
    end
  end
end
