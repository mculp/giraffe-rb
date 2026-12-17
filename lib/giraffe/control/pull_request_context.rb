# frozen_string_literal: true

module Giraffe
  class Control
    # Formats a GitHub pull request's body, comments, reviews, and review
    # threads into deterministic ticket context for Adopt PR runs.
    class PullRequestContext
      def self.format(pr, threads:) = new(pr, threads: threads).to_s

      def initialize(pr, threads:)
        @pr, @threads = pr, threads
      end

      def to_s
        [body_text, section("Pull Request Comments", items: comments), section("Pull Request Reviews", items: reviews),
         section("Review Threads", items: formatted_threads)].compact.join("\n\n")
      end

      private

      attr_reader :pr, :threads

      def body_text
        text = text_of(pr["body"])
        text unless text.empty?
      end

      def section(title, items:)
        return if items.empty?
        "## #{title}\n\n#{items.join("\n")}"
      end

      def comments
        Array(pr["comments"]).filter_map { |item| format_comment(item, timestamp_key: "createdAt") }
      end

      def reviews
        Array(pr["reviews"]).filter_map { |item| format_review(item) }
      end

      def formatted_threads
        Array(threads).filter_map { |thread| format_thread(thread) }
      end

      def format_comment(item, timestamp_key:)
        body = text_of(item["body"])
        return if body.empty?
        "- **@#{author_of(item)}**#{timestamp_tag(item[timestamp_key])}: #{body}"
      end

      def format_review(item)
        body, state = text_of(item["body"]), text_of(item["state"])
        return if body.empty? && (state.empty? || state == "COMMENTED")
        "- **@#{author_of(item)}**#{state.empty? ? '' : " [#{state}]"}#{timestamp_tag(item['submittedAt'])}#{body.empty? ? '' : ": #{body}"}"
      end

      def format_thread(thread)
        nodes = thread["comments"].is_a?(Hash) ? Array(thread["comments"]["nodes"]) : []
        notes = nodes.filter_map { |comment| format_comment(comment, timestamp_key: "updatedAt") }
        return if notes.empty?
        "### #{thread_header(thread)}\n#{notes.join("\n")}"
      end

      def thread_header(thread)
        path = text_of(thread["path"])
        location = path.empty? ? "General" : "#{path}#{thread['line'] ? ":#{thread['line']}" : ''}"
        "#{location} (#{thread_status(thread)})"
      end

      def thread_status(thread)
        flags = [thread["isResolved"] ? "resolved" : "open"]
        flags << "outdated" if thread["isOutdated"]
        flags.join(", ")
      end

      def author_of(item)
        login = item["author"].is_a?(Hash) ? text_of(item["author"]["login"]) : ""
        login.empty? ? "unknown" : login
      end

      def timestamp_tag(value)
        stamp = text_of(value)
        stamp.empty? ? "" : " (#{stamp})"
      end

      def text_of(value) = value.is_a?(String) ? value.strip : ""
    end
  end
end
