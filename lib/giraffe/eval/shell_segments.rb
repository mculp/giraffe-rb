# frozen_string_literal: true

require "strscan"
require_relative "repo_paths"
require_relative "shell_stages"

module Giraffe
  module Eval
    # Splits one shell command into the commands it chains, in order. Quotes and comments are respected, and a heredoc's
    # body stays with the command that reads it instead of being taken for more shell.
    class ShellSegments
      # +chain+ numbers the statements; commands joined by && or || share one. A masked command's exit status is hidden.
      # +directory+ is where it runs, as RepoPaths names it.
      Segment = Struct.new(:text, :body, :chain, :masked, :directory) do
        def blank? = text.strip.empty?
        def bare = text.gsub(ShellSegments::QUIET, "")
        def piped? = ShellStages.of(text).size > 1
        def destination = ShellStages.of(text).first.then { |stage| stage.arguments.find { |word| word != "--" } if stage&.program == "cd" }
      end
      ATOM = /\\.|'[^']*'?|"(?:\\.|[^"\\])*"?|<<</m
      # Where a parenthesis opens no subshell that outlives it.
      QUIET = /\\.|'[^']*'?|"(?:\\.|[^"\\])*"?|\$\([^()]*\)/m
      CASE = /(?:\A|[({]\s*|\b(?:do|then|else)\s+)case\b.*\bin\b/m
      ESAC = /(?:\A|\s)esac\b/
      COMMENT = /(?<=\s)#[^\n]*/
      HEREDOC = /<<-?\s*(?:'([^'\n]+)'|"([^"\n]+)"|\\?([A-Za-z_]\w*))/

      def self.of(command, directory: nil) = new(command.to_s, directory: directory).to_a

      def initialize(command, directory: nil)
        # The leading newline lets a comment at the very start match after whitespace.
        @scan = StringScanner.new("\n#{command}")
        @found, @waiting, @outside, @cases = [], [], [], []
        @joined, @directory = false, directory
        open_segment(chain: 0, masked: false)
      end

      def to_a
        step until scan.eos?
        found.reject(&:blank?).each { |segment| place(segment) }
      end

      private

      attr_reader :scan, :found, :waiting, :outside, :cases, :joined, :directory

      def current = found.last

      # A cd moves every command after it, up to the end of its subshell.
      def place(segment)
        segment.text = segment.text.strip
        segment.directory = directory
        outside.concat([directory] * segment.bare.count("("))
        @directory = RepoPaths.enter(directory, word: segment.destination) if segment.destination
        leave(segment.bare)
      end

      # The parenthesis after a case's pattern closes no subshell, so none opened before the case ends inside it.
      def leave(bare)
        cases << outside.size if bare.match?(CASE)
        cases.pop if bare.match?(ESAC)
        bare.count(")").times { @directory = outside.pop if outside.size > cases.last.to_i }
      end

      def open_segment(chain:, masked:)
        found << Segment.new(+"", +"", chain, masked, nil)
      end

      def step
        return if scan.skip(COMMENT) || heredoc || operator
        current.text << (scan.scan(ATOM) || scan.getch)
      end

      def heredoc
        return if scan.check(/<<</) || !scan.scan(HEREDOC)
        waiting << [(1..3).filter_map { |group| scan[group] }.first, current]
        current.text << scan.matched
      end

      def operator
        return join(masked: false) if scan.skip(/&&/)
        return fall_back if scan.skip(/\|\|/)
        return end_statement if scan.skip(/;+/)
        end_line if scan.skip(/\n/)
      end

      def join(masked:)
        open_segment(chain: current.chain, masked: masked)
        @joined = true
      end

      # Either side of || can hide the other's failure.
      def fall_back
        current.masked = true
        join(masked: true)
      end

      def end_statement
        open_segment(chain: current.chain + 1, masked: false)
        @joined = false
        true
      end

      # A command goes on past a line that ends in && or ||.
      def end_line
        read_bodies
        joined && current.blank? ? true : end_statement
      end

      def read_bodies
        waiting.each { |word, segment| segment.body << body_until(word) }
        waiting.clear
      end

      def body_until(word)
        scan.scan(/.*?^[ \t]*#{Regexp.escape(word)}[ \t]*(?=\n|\z)/m) || scan.scan(/.*/m)
      end
    end
  end
end
