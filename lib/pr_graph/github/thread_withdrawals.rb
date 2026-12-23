# frozen_string_literal: true

module PrGraph
  module GitHub
    # The bots whose latest comment in a review thread says that their finding is resolved. They withdraw only their own
    # comments, and only while that comment stands: when it is deleted or followed up, the finding is open again.
    class ThreadWithdrawals
      # Each leading HTML comment ends at its first close, so the marker is never found past the finding's own text.
      MARKER = /\A(?:\s*(?><!--.*?-->))*\s*✅\s*\**\s*resolved\b/mi

      def initialize(authors) = @authors = authors

      def authors_of(comments)
        latest = comments.to_h { |comment| [authors.classify(comment["author"]), comment["body"].to_s] }
        latest.filter_map { |author, body| author["id"] if author["classification"] == "automated" && body.match?(MARKER) }
      end

      private

      attr_reader :authors
    end
  end
end
