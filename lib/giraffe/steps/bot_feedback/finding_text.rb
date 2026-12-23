# frozen_string_literal: true

module Giraffe
  module Steps
    class BotFeedback
      # Reads what a review bot wrote: the finding without the bot's own decoration, its severity marker, and whether
      # it says that an earlier finding is resolved.
      module FindingText
        LEADING_COMMENTS = /\A(?:\s*<!--.*?-->)+\s*/m
        BADGE = /<!-- (\S+)-badge-begin -->.*?<!-- \1-badge-end -->/m
        LINK_TARGET = /\]\([^)]*\)/
        RESOLVED = /\A✅\s*\**\s*resolved\b/i
        SEVERITIES = {/\A[🔴🟥]/ => "bug", /\A[🟡🟨]/ => "advisory"}.freeze
        UNSPECIFIED = "unspecified"

        def self.plain(body) = body.to_s.scrub.sub(LEADING_COMMENTS, "").gsub(BADGE, "").strip
        def self.redacted(body) = PrGraph::ContentScan.redact(plain(body))
        def self.resolved?(body) = plain(body).match?(RESOLVED)

        def self.severity(body)
          text = plain(body)
          SEVERITIES.find { |marker, _name| text.match?(marker) }&.last || UNSPECIFIED
        end

        # A bot rewrites the commit and line numbers in its own links when it looks at a new head. That is not a new finding.
        def self.same_finding?(*bodies) = bodies.map { |body| plain(body).gsub(LINK_TARGET, "]") }.uniq.one?
      end
    end
  end
end
