# frozen_string_literal: true

require_relative "../errors"

module Giraffe
  module Auspecs
    # Why a plan may not narrow a run. The message starts with a stable code, so the evidence can be searched, and
    # the caller answers it by running the full suite.
    class Fallback < Error
      def self.build(code, detail:) = new("#{code}: #{Text.line(detail, limit: 200)}")
    end

    # Text from a planner or a repository, made fit for one line of evidence.
    module Text
      ELLIPSIS = "..."

      def self.line(value, limit:)
        text = value.to_s.scrub.gsub(/[[:cntrl:][:space:]]+/, " ").strip
        text.size > limit ? text[0, limit - ELLIPSIS.size] + ELLIPSIS : text
      end
    end
  end
end
