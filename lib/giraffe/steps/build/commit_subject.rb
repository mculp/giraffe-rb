# frozen_string_literal: true

module Giraffe
  module Steps
    class Build
      # Builds a unique, imperative <= 72-character commit subject from a BUILD batch's summary or fallback intent.
      class CommitSubject
        SUBJECT_LIMIT = 72
        TAG_LIMIT = 24
        PAST = %w[Added Moved Fixed Removed Renamed Replaced Updated Changed Extracted Made Wrote Ran Kept Took Built
                  Split Handled Introduced Simplified Restored Reordered Tightened Dropped Wired Pinned].zip(
                    %w[Add Move Fix Remove Rename Replace Update Change Extract Make Write Run Keep Take Build
                       Split Handle Introduce Simplify Restore Reorder Tighten Drop Wire Pin]
                  ).to_h.freeze

        def initialize(unit:, assignment:, taken:)
          @unit, @assignment, @taken = unit, assignment, taken
        end

        def for(output)
          text = summary_line(output.is_a?(Hash) ? output["summary"] : nil) || fallback
          candidate = shorten(text, limit: SUBJECT_LIMIT)
          taken.include?(candidate) ? unique_subject(text) : candidate
        end

        private

        attr_reader :unit, :assignment, :taken

        def unique_subject(text)
          candidate = suffixed(text, suffix: " (#{unit_tag})")
          return candidate unless taken.include?(candidate)
          (2..).lazy.map { |n| suffixed(text, suffix: " (#{unit_tag} ##{n})") }.find { |alt| !taken.include?(alt) }
        end

        def unit_tag = unit.to_s[0, TAG_LIMIT].sub(/[-_\s]+\z/, "").then { |part| part.empty? ? "unit" : part }
        def suffixed(text, suffix:) = "#{shorten(text, limit: [SUBJECT_LIMIT - suffix.length, 1].max)}#{suffix}"

        def summary_line(text)
          line = text.to_s.lines.map { |each| each.strip.sub(/[.:;,]+\z/, "") }.find { |each| !each.empty? }
          line && imperative(line[0].upcase + line[1..])
        end

        def imperative(line)
          first, rest = line.split(/\s+/, 2)
          verb = PAST.fetch(first, first)
          rest ? "#{verb} #{rest}" : verb
        end

        def fallback
          intent = summary_line(assignment.dig("assignment", "intent")) if assignment["assignment"].is_a?(Hash)
          return intent if intent
          return "Fix verification failures" if unit == "verification-fix"
          round = unit[/\Afix-(\d+)\z/, 1]
          round ? "Fix review findings (round #{round.to_i + 1})" : "Fix review findings"
        end

        def shorten(text, limit:)
          return text if text.length <= limit
          cut = text[0, limit + 1]
          cut = cut.include?(" ") ? cut.sub(/\s+\S*\z/, "") : text[0, limit]
          cut.rstrip
        end
      end
    end
  end
end
