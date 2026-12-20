# frozen_string_literal: true

module PrGraph
  module GitHub
    # Strips ANSI colors and `gh run view --log-failed` prefixes so markers can be matched on the content alone.
    module LogLine
      ANSI = /\e\[[0-9;]*[A-Za-z]/
      PREFIX = /\A(?:[^\t]*\t[^\t]*\t)?(?:\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z )?/

      def self.normalize(line)
        line.gsub(ANSI, "").sub(PREFIX, "").lstrip
      end
    end
  end
end
