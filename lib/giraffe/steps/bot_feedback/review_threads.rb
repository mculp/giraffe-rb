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

        private

        attr_reader :threads
      end
    end
  end
end
