# frozen_string_literal: true

module Giraffe
  module Steps
    class BotFeedback
      # Where the manifest's review threads are. A manifest without threads answers nil.
      class ReviewThreads
        def initialize(manifest)
          @threads = Array(manifest["threads"]).to_h { |thread| [thread["thread_id"], thread] }
        end

        def location(item) = threads[item["thread_id"]]&.slice("path", "line")

        # Whether this is the comment that a thread is about, and not a reply in it.
        def opens?(item) = !item["thread_id"].nil? && threads.dig(item["thread_id"], "comment_ids", 0) == item["remote_id"]

        private

        attr_reader :threads
      end
    end
  end
end
