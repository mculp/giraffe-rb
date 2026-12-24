# frozen_string_literal: true

require "strscan"

module Giraffe
  class Doctor
    # Splits a shell script into the word lists of its simple commands. It reads quotes, escapes, comments and line
    # continuations; it expands nothing.
    class ShellLexer
      RULES = {
        /\\\n/ => :skip, /[ \t\r]+/ => :end_word, /[;|&\n()]/ => :end_command, /'([^']*)'/ => :quoted,
        /"((?:\\.|[^"\\])*)"/m => :double_quoted, /\\(.)/ => :quoted, /#/ => :hash,
        /[^ \t\r\n;|&()'"\\#]+/ => :plain, /./m => :skip
      }.freeze

      def self.commands(script) = new(script).commands

      def initialize(script)
        @scanner = StringScanner.new(script)
        @done, @words, @word = [], [], nil
      end

      def commands
        step until scanner.eos?
        end_command
        done
      end

      private

      attr_reader :scanner, :done, :words, :word

      def step
        action = RULES.find { |pattern, _| scanner.scan(pattern) }.last
        send(action)
      end

      def skip = nil
      def plain = append(scanner.matched)
      def quoted = append(scanner[1])
      def double_quoted = append(scanner[1].gsub(/\\\n/, "").gsub(/\\([$`"\\])/, '\1'))
      def append(text) = @word = "#{word}#{text}"

      # A hash starts a comment only at the start of a word.
      def hash = word ? plain : scanner.skip(/[^\n]*/)

      def end_word
        words << word if word
        @word = nil
      end

      def end_command
        end_word
        done << words unless words.empty?
        @words = []
      end
    end
  end
end
