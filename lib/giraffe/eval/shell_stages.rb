# frozen_string_literal: true

module Giraffe
  module Eval
    # The programs of one shell pipeline: each with its arguments and the files its output is redirected to.
    class ShellStages
      Stage = Struct.new(:words, :outputs) do
        # Past the shell's own keywords, variable assignments and programs that only launch another.
        def command = words.drop_while { |word| ShellStages::PREFIX.match?(word) }
        def program = File.basename(command.first.to_s)
        def arguments = command.drop(1)
        def operands = arguments.reject { |word| word.start_with?("-") }
      end
      PREFIX = /\A(?:do|then|else|if|while|until|time|!|\{|\(|command|sudo|env|exec|bundle|xargs|-\S*|\{\}|\w+=.*|[A-Z][A-Z0-9_]*)\z/m
      REDIRECT = /(?:\d+|&)?>>?(?:&\d*-?|\|)?/
      INPUT = /<<<|<<-?|</
      WORD = /(?:\\.|'[^']*'?|"(?:\\.|[^"\\])*"?|\$\([^()]*\)|[^\s|<>()'"\\])+/m
      TOKEN = /#{REDIRECT}|#{INPUT}|#{WORD}|\|&?|[()]/m
      QUOTED = /\\(.)|'([^']*)'?|"((?:\\.|[^"\\])*)"?/m

      def self.of(text) = new(text).to_a

      def self.unquote(word)
        word.gsub(QUOTED) { Regexp.last_match(1) || Regexp.last_match(2) || Regexp.last_match(3).gsub(/\\(["\\$`])/, '\1') }
      end

      def initialize(text)
        @tokens = text.to_s.scan(TOKEN)
        @stages = [Stage.new([], [])]
      end

      def to_a
        take(tokens.shift) until tokens.empty?
        stages
      end

      private

      attr_reader :tokens, :stages

      def take(token)
        return stages << Stage.new([], []) if token.match?(/\A\|&?\z/)
        return redirect(token) if token.match?(/\A#{REDIRECT}\z/)
        return tokens.shift if token.match?(/\A(?:#{INPUT})\z/)
        stages.last.words << self.class.unquote(token) unless token.match?(/\A[()]\z/)
      end

      # 2>&1 names no file.
      def redirect(token)
        stages.last.outputs << self.class.unquote(tokens.shift.to_s) unless token.match?(/&[\d-]/)
      end
    end
  end
end
