# frozen_string_literal: true

module Giraffe
  class Observer
    module ArtifactScalars
      DIGEST_PATTERNS = {sha: PrGraph::EventLog::GIT_SHA, digest: /\A[0-9a-f]{64}\z/}.freeze
      ABSOLUTE_PATH = %r{(?:\A|[^\p{Alnum}_./+<-])(?:file:|(?:[A-Z]:|~)?[/\\])[^\s`'")\]>]}i
      SCREEN_FAILURE = "A screen check failed"
      BASELINE_FAILURE = "An unmutated spec failed from a clean checkout"
      BASELINE_PATTERN = / fails from a clean checkout with no mutation applied \(exit -?\d+\):/

      RULES = {
        integer: ->(value, _) { value if value.is_a?(Integer) && value.bit_length <= 53 },
        boolean: ->(value, _) { value if value == true || value == false },
        sha: ->(value, _) { value if value.is_a?(String) && DIGEST_PATTERNS[:sha].match?(value) },
        digest: ->(value, _) { value if value.is_a?(String) && DIGEST_PATTERNS[:digest].match?(value) },
        text: ->(value, limit) { text(value, limit: limit) },
        check_reason: ->(value, limit) { check_reason(value, limit: limit) }
      }.freeze
      private_constant :RULES

      def self.project(kind, value:, limit:)
        rule = RULES[kind]
        rule&.call(value, limit)
      end

      def self.check_reason(value, limit:)
        return SCREEN_FAILURE if value.is_a?(String) && value.start_with?("#{SCREEN_FAILURE}:")
        return BASELINE_FAILURE if value.is_a?(String) && BASELINE_PATTERN.match?(value)
        text(value, limit: limit)
      end
      private_class_method :check_reason

      def self.text(value, limit:)
        return unless value.is_a?(String) && !value.strip.empty? && !ABSOLUTE_PATH.match?(value)
        return value if value.bytesize <= limit
        value.byteslice(0, limit - 3).scrub("") + "…"
      end
      private_class_method :text
    end
  end
end
