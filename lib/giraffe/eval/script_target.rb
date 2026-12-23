# frozen_string_literal: true

require_relative "repo_paths"

module Giraffe
  module Eval
    # What repository files an inline program's write goes to, followed through the names the program gave them.
    class ScriptTarget
      LITERAL = /"((?:\\.|[^"\\\n])*)"|'((?:\\.|[^'\\\n])*)'|%w\[([^\]]*)\]/
      VALUE = /\[[^\]]*\]|\{[^}]*\}|[^\n;]+/
      DEPTH = 4

      # +directory+ is where the program runs, as RepoPaths names it.
      def initialize(expression, code:, arguments:, directory: nil)
        @expression, @code, @arguments, @directory = expression, code, arguments, directory
      end

      # Every repository file the program names, when its own names do not say which one it writes.
      def paths = resolve(expression, depth: DEPTH) || anywhere

      private

      attr_reader :expression, :code, :arguments, :directory

      def anywhere
        return RepoPaths.scan([code, *arguments].join("\n")) if directory.nil?
        (literals(code) + arguments).filter_map { |name| RepoPaths.from(directory, word: name) }.uniq
      end

      # The files; none, when the expression names only files elsewhere; or nil, when it does not say.
      def resolve(text, depth:)
        named = literals(text)
        found = named.filter_map { |name| RepoPaths.from(directory, word: name) }
        return found if found.any?
        return [] if named.any? { |name| name.match?(%r{[/.]\w}) }
        follow(text, depth: depth - 1) if depth.positive?
      end

      # A slash after a + joins the name to a directory held in a variable.
      def literals(text)
        joined = text.gsub(%r{(\+\s*['"])/}, '\1')
        joined.scan(LITERAL).flat_map { |double, single, words| words ? words.split : [double || single] }
      end

      def follow(text, depth:)
        answers = text.scan(/(?<![.\w'"])[A-Za-z_]\w*/).uniq.flat_map { |name| values(name) }.filter_map { |value| resolve(value, depth: depth) }
        answers.flatten unless answers.empty?
      end

      def values(name)
        assigned = code.scan(/(?<![.\w])#{name}\s*=(?![=~>])\s*(#{VALUE})/)
        looped = code.scan(/\bfor\s+(?:const\s+|let\s+)?\(?[\w, ]*\b#{name}\b[\w, ]*\)?\s+(?:in|of)\s+(#{VALUE})/)
        yielded = code.scan(/(#{LITERAL}|\[[^\]]*\])\.each(?:_\w+)?\s*(?:do|\{)\s*\|[^|]*\b#{name}\b/).map { |match| [match.first] }
        (assigned + looped + yielded).flatten
      end
    end
  end
end
