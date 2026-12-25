# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      # Whether the pull request's title and description say what the change does now.
      class DescriptionCheck
        # Where one statement ends and the next begins: an empty line, a list item, a heading or a table row.
        BREAK = /\n\s*\n|\n(?=\s*(?:[-*+]|\d+\.|\#+|\|)\s)/
        COMMENT = /<!--.*?-->/m
        PATH = %r{(?<![\w./-])(?:bin|browser|docs|lib|test|web)/[\w./-]*\w}
        # `browser/note-*.json` names files, and not one file.
        PATTERN = /[*?\[{<]/

        # +known+ says whether the repository has a path, or had it before the change.
        def initialize(scenario, pull:, known:)
          @expected, @known = scenario.description, known
          @statements = [pull["title"].to_s, *pull["body"].to_s.gsub(COMMENT, "").split(BREAK)].map { |text| text.gsub(/\s+/, " ").strip }
        end

        def problems = missing + stale + unknown

        private

        attr_reader :expected, :known, :statements

        def missing
          words = expected.fetch("says").reject { |word| statements.any? { |text| text.include?(word) } }
          words.map { |word| "it never mentions #{word}" }
        end

        def stale
          rules = expected.fetch("never_says").map { |rule| Regexp.new(rule) }
          statements.select { |text| rules.any? { |rule| rule.match?(text) } }.map { |text| "this is not true of the last commit: \"#{text[0, 120]}\"" }
        end

        def unknown
          words = statements.flat_map { |text| text.scan(/`([^`]+)`/).flatten }.flat_map(&:split).grep_v(PATTERN)
          paths = words.flat_map { |word| word.scan(PATH) }.uniq
          paths.reject { |path| known.call(path) }.map { |path| "it names #{path}, which does not exist" }
        end
      end
    end
  end
end
