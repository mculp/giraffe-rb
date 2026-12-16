# frozen_string_literal: true

require_relative "artifact_shapes"

module Giraffe
  class Observer
    # Shapes enumerate fields the panel may display. A leaf accepts only its
    # declared scalar type, so an unexpected nested object cannot bypass filtering.
    class ArtifactPreview
      SHAPES = ArtifactShapes::SHAPES
      MAX_PREVIEW_BYTES = 60 * 1024
      PREVIEW_LIMITS = [[2048, 24], [1024, 12], [512, 6], [256, 3], [128, 1]].freeze
      DIGEST_PATTERNS = {sha: PrGraph::EventLog::GIT_SHA, digest: /\A[0-9a-f]{64}\z/}.freeze
      ABSOLUTE_PATH = %r{(?:\A|[^\p{Alnum}_./+<-])(?:file:|(?:[A-Z]:|~)?[/\\])[^\s`'")\]>]}i
      SCREEN_FAILURE = "A screen check failed"
      BASELINE_FAILURE = "An unmutated spec failed from a clean checkout"
      BASELINE_PATTERN = / fails from a clean checkout with no mutation applied \(exit -?\d+\):/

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

      def object(shape, value:, prefix: nil)
        return unless value.is_a?(Hash)
        shape.to_h { |key, field| [key.to_s, project(field, value: value[key.to_s], path: join_path(prefix, key: key))] }.compact
      end

      def project(shape, value:, path: nil)
        return omit_empty(object(shape, value: value, prefix: path)) if shape.is_a?(Hash)
        return list(shape.first, value: value, path: path) if shape.is_a?(Array)
        scalar(shape, value: value)
      end

      def list(item, value:, path:)
        return unless value.is_a?(Array)
        truncations[path] = value.length if path && value.length > item_limit
        items = value.first(item_limit).map { |entry| project(item, value: entry) }.compact
        items unless items.empty? && !value.empty?
      end

      def join_path(prefix, key:) = prefix ? "#{prefix}.#{key}" : key.to_s

      def omit_empty(value)
        value if value && !value.empty?
      end

      def scalar(kind, value:)
        return value if kind == :integer && value.is_a?(Integer) && value.bit_length <= 53
        return value if kind == :boolean && (value == true || value == false)
        return value if value.is_a?(String) && DIGEST_PATTERNS[kind]&.match?(value)
        return text(value) if kind == :text
        check_reason(value) if kind == :check_reason
      end

      def check_reason(value)
        return SCREEN_FAILURE if value.is_a?(String) && value.start_with?("#{SCREEN_FAILURE}:")
        return BASELINE_FAILURE if value.is_a?(String) && BASELINE_PATTERN.match?(value)
        text(value)
      end

      def text(value)
        return unless value.is_a?(String) && !value.strip.empty? && !ABSOLUTE_PATH.match?(value)
        return value if value.bytesize <= text_bytes
        value.byteslice(0, text_bytes - 3).scrub("") + "…"
      end
    end
    private_constant :ArtifactPreview
  end
end
