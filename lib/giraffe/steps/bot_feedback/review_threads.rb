# frozen_string_literal: true

module Giraffe
  module Steps
    class BotFeedback
      # The manifest's review threads, looked up by the comment they hold. A manifest without threads answers nil.
      class ReviewThreads
        def initialize(manifest)
          @threads = Array(manifest["threads"]).to_h { |thread| [thread["thread_id"], thread] }
          @comments = Array(manifest["feedback"]).select { |item| item["thread_id"] && item["remote_state"] == "active" }.group_by { |item| item["thread_id"] }
        end

        def location(item) = threads[item["thread_id"]]&.slice("path", "line")

        # Only the author of a finding can withdraw it, and only with its latest word in the thread.
        def withdrawn?(item)
          own = comments.fetch(item["thread_id"], []).select { |comment| comment.dig("author", "id") == item.dig("author", "id") }
          own.any? && FindingText.resolved?(own.max_by { |comment| position(comment) }["body"])
        end

        private

        attr_reader :threads, :comments

        def position(comment)
          ids = Array(threads.dig(comment["thread_id"], "comment_ids"))
          [ids.index(comment["remote_id"]) || ids.length, comment["updated_at"].to_s]
        end
      end
    end
  end
end
