# frozen_string_literal: true

module Giraffe
  module Steps
    class BotFeedback
      # Recognizes account, authentication or setup notices a bot posts instead of a real review.
      module ErrorNotice
        PATTERN = Regexp.union(
          "could not match github user", "make sure your github account is linked", "account is not linked",
          "unable to authenticate", "authentication failed", "subscription required", "quota exceeded"
        ).then { |union| Regexp.new(union.source, Regexp::IGNORECASE) }
        EXCERPT_LENGTH = 200

        def self.match?(item) = item["body"].to_s.match?(PATTERN)
        def self.excerpt(item) = item["body"].to_s.strip.gsub(/\s+/, " ")[0, EXCERPT_LENGTH]
      end
    end
  end
end
