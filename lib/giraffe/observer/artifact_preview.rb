# frozen_string_literal: true

require_relative "artifact_shapes"
require_relative "artifact_scalars"

module Giraffe
  class Observer
    # Shapes enumerate fields the panel may display. A leaf accepts only its
    # declared scalar type, so an unexpected nested object cannot bypass filtering.
    class ArtifactPreview
      SHAPES = ArtifactShapes::SHAPES
      ABSOLUTE_PATH = ArtifactScalars::ABSOLUTE_PATH
      MAX_PREVIEW_BYTES = 60 * 1024
      PREVIEW_LIMITS = [[2048, 24], [1024, 12], [512, 6], [256, 3], [128, 1]].freeze

      Result = Data.define(:content, :truncated)
      private_constant :Result

      def self.supports?(family) = SHAPES.key?(family)

      def initialize(family, source:)
        @shape, @source = SHAPES.fetch(family), source
      end

      def content = render&.content

      def truncated = render&.truncated || {}

      def limited?(content) = content != source

      private

      attr_reader :shape, :source, :text_bytes, :item_limit, :truncations

      def render
        @render ||= PREVIEW_LIMITS.lazy.filter_map { |limits| preview_at(limits) }.first
      end

      def preview_at(limits)
        @text_bytes, @item_limit = limits
        @truncations = {}
        preview = object(shape, value: source)
        Result.new(content: preview, truncated: truncations) if JSON.pretty_generate(preview).bytesize <= MAX_PREVIEW_BYTES
      end

      def object(fields, value:, prefix: nil)
        return unless value.is_a?(Hash)
        fields.to_h { |key, field| [key.to_s, project(field, value: value[key.to_s], path: join_path(prefix, key: key))] }.compact
      end

      def project(field, value:, path: nil)
        return omit_empty(object(field, value: value, prefix: path)) if field.is_a?(Hash)
        return list(field.first, value: value, path: path) if field.is_a?(Array)
        ArtifactScalars.project(field, value: value, limit: text_bytes)
      end

      def list(item, value:, path:)
        return unless value.is_a?(Array)
        truncations[path] = value.length if path && value.length > item_limit
        items = value.first(item_limit).map { |entry| project(item, value: entry) }.compact
        items unless items.empty? && !value.empty?
      end

      def join_path(prefix, key:) = prefix ? "#{prefix}.#{key}" : key.to_s

      def omit_empty(value) = (value if value && !value.empty?)
    end
    private_constant :ArtifactPreview
  end
end
