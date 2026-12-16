# frozen_string_literal: true

require_relative "thread_queries"

module PrGraph
  module GitHub
    class ThreadParser
      Snapshot = Data.define(:threads, :by_comment)

      def initialize(transport, authors:)
        @transport, @authors = transport, authors
      end

      def open(pull)
        pages(pull, query: ThreadQueries::OPEN_THREADS_QUERY).map { |thread| open_thread(thread) }
      end

      def fetch(pull)
        threads = []
        by_comment = {}
        pages(pull, query: ThreadQueries::THREAD_QUERY).each { |thread| collect(thread, threads: threads, by_comment: by_comment) }
        Snapshot.new(threads, by_comment)
      end

      private

      attr_reader :transport, :authors

      def pages(pull, query:)
        owner, name = pull.repo.split("/", 2)
        rows = transport.capture_json("gh", "api", "graphql", "--paginate", "--slurp",
                                      "-f", "query=#{query}", "-F", "owner=#{owner}", "-F", "name=#{name}", "-F", "number=#{pull.number}")
        FeedbackValues.fail!("paginated review thread response must contain object pages") unless rows.is_a?(Array) && rows.any? && rows.all?(Hash)
        rows.flat_map { |row| nodes(row) }
      end

      def nodes(row)
        row.dig("data", "repository", "pullRequest", "reviewThreads", "nodes") || FeedbackValues.fail!("review thread response is missing nodes")
      end

      def open_thread(thread)
        id = thread_id(thread)
        first = thread.dig("comments", "nodes", 0) || FeedbackValues.fail!("review thread #{id} has no comments")
        visibility(thread).merge("thread_id" => id, "path" => thread["path"], "line" => thread["line"],
                                 "comment_id" => comment_id(first), "author" => authors.classify(first["author"]))
          .slice("thread_id", "is_resolved", "is_outdated", "path", "line", "comment_id", "author")
      end

      def collect(thread, threads:, by_comment:)
        id = thread_id(thread)
        comments = comments(thread, id: id)
        ids = comments.map { |comment| unseen_comment(comment, by_comment: by_comment) }
        normalized = normalize(thread, id: id, comments: comments, ids: ids)
        index(normalized, threads: threads, by_comment: by_comment)
      end

      def index(thread, threads:, by_comment:)
        threads << thread
        thread.fetch("comment_ids").each { |comment| by_comment[comment] = thread }
      end

      def thread_id(thread) = FeedbackValues.identity!(thread["id"], label: "review thread identity")
      def comment_id(comment) = FeedbackValues.identity!(comment["id"], label: "review thread comment identity")

      def comments(thread, id:)
        rows = thread.dig("comments", "nodes") || FeedbackValues.fail!("review thread #{id} is missing comments")
        total = thread.dig("comments", "totalCount")
        FeedbackValues.fail!("review thread #{id} has unpaginated nested comments") unless total.is_a?(Integer) && total == rows.length
        FeedbackValues.fail!("review thread #{id} has no comments") if rows.empty?
        rows
      end

      def unseen_comment(comment, by_comment:)
        id = comment_id(comment)
        FeedbackValues.fail!("review comment #{id} belongs to multiple threads") if by_comment.key?(id)
        id
      end

      def normalize(thread, id:, comments:, ids:)
        content = {"path" => thread["path"], "line" => thread["line"], "comment_ids" => ids}
        revision = content.merge(visibility(thread)).merge(freshness(comments))
        {"thread_id" => id, "revision" => FeedbackValues.digest(revision), "content_sha256" => FeedbackValues.digest(content)}
          .merge(revision).slice("thread_id", "revision", "content_sha256", "is_resolved", "is_outdated", "path", "line", "comment_ids", "relevant_sha", "updated_at")
      end

      def visibility(thread) = {"is_resolved" => thread.fetch("isResolved"), "is_outdated" => thread.fetch("isOutdated")}

      def freshness(comments)
        updated = comments.filter_map { |comment| comment["updatedAt"] }.max
        FeedbackValues.timestamp!(updated, label: "review thread updated_at")
        sha = comments.reverse_each.lazy.map { |comment| comment.dig("commit", "oid") || comment.dig("originalCommit", "oid") }.find(&:itself)
        FeedbackValues.pattern!(sha, label: "review thread relevant SHA", pattern: EventLog::GIT_SHA) if sha
        {"updated_at" => updated, "relevant_sha" => sha}
      end
    end
  end
end
