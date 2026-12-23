# frozen_string_literal: true

module PrGraph
  module GitHub
    class FeedbackItems
      Content = Data.define(:kind, :id, :database, :body, :author)
      Context = Data.define(:sha, :updated, :review, :thread, :resolution)

      def initialize(authors) = @authors = authors

      def issue_comment(row)
        normalize(content(row, kind: "issue_comment"), context: Context.new(nil, row["updated_at"], nil, nil, "not_applicable"))
      end

      def review(row)
        context = Context.new(row["commit_id"], row["submitted_at"], row["state"], nil, "not_applicable")
        normalize(content(row, kind: "review"), context: context)
      end

      def thread_comment(row, indexed:)
        id = FeedbackValues.identity!(row["node_id"], label: "review comment identity")
        thread = indexed[id] || FeedbackValues.fail!("review comment #{id} is missing its thread identity")
        # GitHub moves commit_id to each new head the comment still applies to. The original is the commit that was read.
        sha = row.values_at("original_commit_id", "commit_id").compact.first
        context = Context.new(sha, row["updated_at"], nil, thread.fetch("thread_id"), resolution(thread, author: row.dig("user", "node_id")))
        normalize(content(row, kind: "review_comment"), context: context)
      end

      private

      attr_reader :authors

      def content(row, kind:) = Content.new(kind, *row.values_at("node_id", "id", "body", "user"))

      def resolution(thread, author:)
        return "resolved" if thread["is_resolved"]
        return "resolved" if thread["withdrawn_by"].include?(author)
        return "outdated" if thread["is_outdated"]
        "unresolved"
      end

      def normalize(item, context:)
        validate!(item, context: context)
        source = fingerprint(item, context: context)
        {"feedback_id" => "#{item.kind}:#{item.id}", "kind" => item.kind, "remote_id" => item.id,
         "revision" => FeedbackValues.digest(source), "content_sha256" => source["content_sha256"], "body" => item.body}
          .merge(public_fields(source))
      end

      def public_fields(source)
        source.slice("author", "relevant_sha", "thread_id", "review_state", "resolution_state", "remote_state", "updated_at")
          .merge("previous_revision" => nil)
      end

      def validate!(item, context:)
        FeedbackValues.identity!(item.id, label: "#{item.kind} identity")
        FeedbackValues.fail!("#{item.kind} database identity is missing") unless item.database.is_a?(Integer) && item.database.positive?
        FeedbackValues.fail!("#{item.kind} body is missing") unless item.body.is_a?(String)
        FeedbackValues.timestamp!(context.updated, label: "#{item.kind} updated_at")
        FeedbackValues.pattern!(context.sha, label: "#{item.kind} relevant SHA", pattern: EventLog::GIT_SHA) if context.sha
      end

      def fingerprint(item, context:)
        {"remote_id" => item.id, "database_id" => item.database, "kind" => item.kind, "content_sha256" => Digest::SHA256.hexdigest(item.body),
         "author" => authors.classify(item.author), "relevant_sha" => context.sha, "updated_at" => context.updated, "review_state" => context.review,
         "thread_id" => context.thread, "resolution_state" => context.resolution, "remote_state" => "active"}
      end
    end
  end
end
