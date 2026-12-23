# frozen_string_literal: true

require "strscan"

module Giraffe
  module Eval
    # Splits one shell command into the commands it chains, in order. Quotes and comments are respected, and a heredoc's
    # body stays with the command that reads it instead of being taken for more shell.
    class ShellSegments
      # +chain+ numbers the statements; commands joined by && or || share one. A masked command's exit status is hidden.
      Segment = Struct.new(:text, :body, :chain, :masked) do
        def blank? = text.strip.empty?
      end
      ATOM = /\\.|'[^']*'?|"(?:\\.|[^"\\])*"?|<<</m
      COMMENT = /(?<=\s)#[^\n]*/
      HEREDOC = /<<-?\s*(?:'([^'\n]+)'|"([^"\n]+)"|\\?([A-Za-z_]\w*))/

      def self.of(command) = new(command.to_s).to_a

      def initialize(command)
        # The leading newline lets a comment at the very start match after whitespace.
        @scan = StringScanner.new("\n#{command}")
        @found, @waiting = [], []
        @joined = false
        open_segment(chain: 0, masked: false)
      end

      def to_a
        step until scan.eos?
        found.reject(&:blank?).each { |segment| segment.text = segment.text.strip }
      end

      private

      attr_reader :scan, :found, :waiting, :joined

      def current = found.last

      def open_segment(chain:, masked:)
        found << Segment.new(+"", +"", chain, masked)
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
