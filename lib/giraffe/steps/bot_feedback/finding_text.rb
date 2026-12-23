# frozen_string_literal: true

module Giraffe
  module Steps
    class BotFeedback
      # Reads what a review bot wrote: the finding without the bot's own decoration, and its severity marker.
      module FindingText
        LEADING_COMMENTS = /\A(?:\s*<!--.*?-->)+\s*/m
        BADGE = /<!-- (\S+)-badge-begin -->.*?<!-- \1-badge-end -->/m
        SOURCE_LINK = %r{(https://[^/\s]+/[^/\s]+/[^/\s]+/blob/)\h{40}/([^\s)#]+)(?:#L\d+(?:-L\d+)?)?(?:\s+"[^"]*")?}
        # The scanner knows a private key by its header alone, so the whole block goes, or all that follows a cut-off one.
        PRIVATE_KEY = /-----BEGIN [A-Z ]*PRIVATE KEY(?: BLOCK)?-----.*?(?:-----END [A-Z ]*PRIVATE KEY(?: BLOCK)?-----|\z)/m
        SEVERITIES = {/\A[🔴🟥]/ => "bug", /\A[🟡🟨]/ => "advisory"}.freeze
        UNSPECIFIED = "unspecified"

        def self.plain(body) = body.to_s.scrub.sub(LEADING_COMMENTS, "").gsub(BADGE, "").strip
        def self.masked(text) = PrGraph::ContentScan.redact(text.gsub(PRIVATE_KEY, "[REDACTED]"))
        def self.redacted(body) = masked(plain(body))

        def self.severity(body)
          text = plain(body)
          SEVERITIES.find { |marker, _name| text.match?(marker) }&.last || UNSPECIFIED
        end

        # A bot moves the commit and lines in its own source links when it looks at a new head. That is not a new
        # finding, but a link to another file is.
        def self.same_finding?(*bodies) = bodies.map { |body| plain(body).gsub(SOURCE_LINK, '\1\2') }.uniq.one?
      end
    end
  end
end
