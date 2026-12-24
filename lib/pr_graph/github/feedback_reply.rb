# frozen_string_literal: true

module PrGraph
  module GitHub
    class FeedbackReply
      QUERY = "mutation($thread:ID!, $body:String!) { addPullRequestReviewThreadReply(input:{pullRequestReviewThreadId:$thread, body:$body}) { comment { id } } }"
      RESOLVE = "mutation($thread:ID!) { resolveReviewThread(input:{threadId:$thread}) { thread { id isResolved } } }"
      MARKER = "<!-- giraffe-reply:"

      def initialize(transport) = @transport = transport

      def send_to(pull, item:, message:)
        validate!(item, message: message)
        marker = "#{MARKER}#{Digest::SHA256.hexdigest(message[:idempotency_key])} -->"
        existing = sent_reply(pull, marker: marker)
        id = existing || post(pull, item: item, text: "#{message[:body]}\n\n#{marker}")
        {"feedback_id" => item.fetch("feedback_id"), "reply_id" => id, "sent" => !existing}
      end

      # Resolving a thread that is already resolved changes nothing, so this can be asked again after an interruption.
      def resolve(item)
        automated!(item)
        thread = item.fetch("thread_id")
        result = transport.capture_json("gh", "api", "graphql", "-f", "query=#{RESOLVE}", "-F", "thread=#{thread}")
        FeedbackValues.fail!("review thread #{thread} was not resolved") unless result.dig("data", "resolveReviewThread", "thread", "isResolved") == true
        {"feedback_id" => item.fetch("feedback_id"), "thread_id" => thread, "resolved" => true}
      end

      private

      attr_reader :transport

      def automated!(item)
        FeedbackValues.fail!("replies go only to automated feedback") unless item.dig("author", "classification") == "automated"
      end

      def validate!(item, message:)
        automated!(item)
        FeedbackValues.identity!(message[:idempotency_key], label: "reply idempotency key")
        body = message[:body]
        FeedbackValues.fail!("reply body is missing") unless body.is_a?(String) && !body.strip.empty?
      end

      def sent_reply(pull, marker:)
        issue = FeedbackPages.new(transport).get(pull.issue_comments)
        review = FeedbackPages.new(transport).get(pull.review_comments)
        (issue + review).find { |comment| comment["body"].to_s.include?(marker) }&.fetch("node_id")
      end

      def post(pull, item:, text:)
        return thread_reply(item.fetch("thread_id"), text: text) if item["kind"] == "review_comment"
        transport.capture_json("gh", "api", "-X", "POST", pull.issue_comments, "-f", "body=#{text}").fetch("node_id")
      end

      def thread_reply(thread, text:)
        result = transport.capture_json("gh", "api", "graphql", "-f", "query=#{QUERY}", "-F", "thread=#{thread}", "-f", "body=#{text}")
        result.dig("data", "addPullRequestReviewThreadReply", "comment", "id") || FeedbackValues.fail!("review thread reply returned no comment")
      end
    end

    class FeedbackPages
      def initialize(transport) = @transport = transport

      def get(endpoint)
        value = transport.pages("#{endpoint}?per_page=100")
        unless value.is_a?(Array) && value.any? && value.all?(Array)
          FeedbackValues.fail!("paginated GitHub feedback response must contain array pages")
        end
        value.flatten
      end

      private

      attr_reader :transport
    end
  end
end
