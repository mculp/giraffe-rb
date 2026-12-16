# frozen_string_literal: true

module PrGraph
  module Contracts
    class FeedbackThreads
      THREAD_KEYS = %w[comment_ids content_sha256 is_outdated is_resolved line path relevant_sha revision thread_id updated_at].freeze

      def initialize(checks:)
        @checks = checks
      end

      def index(threads)
        indexed = threads.to_h { |thread| index_thread!(thread) }
        checks.fail!("duplicate feedback thread identity") unless indexed.length == threads.length
        indexed
      end

      private

      attr_reader :checks

      def index_thread!(thread)
        validate!(thread)
        [thread.fetch("thread_id"), thread]
      end

      def validate!(thread)
        validate_identity!(thread)
        validate_location!(thread)
        validate_comments!(thread["comment_ids"])
        checks.git_sha!(thread["relevant_sha"], label: "feedback thread relevant_sha") if thread["relevant_sha"]
        checks.timestamp!(thread["updated_at"], label: "feedback thread updated_at")
      end

      def validate_identity!(thread)
        checks.exact_keys!(thread, fields: THREAD_KEYS, label: "feedback thread")
        checks.identity!(thread["thread_id"], label: "feedback thread identity")
        checks.sha256!(thread["revision"], label: "feedback thread revision")
        checks.sha256!(thread["content_sha256"], label: "feedback thread content_sha256")
      end

      def validate_location!(thread)
        checks.fail!("feedback thread is_resolved must be boolean") unless [true, false].include?(thread["is_resolved"])
        checks.fail!("feedback thread is_outdated must be boolean") unless [true, false].include?(thread["is_outdated"])
        checks.fail!("feedback thread path must be a string or null") unless thread["path"].nil? || thread["path"].is_a?(String)
        checks.fail!("feedback thread line must be an integer or null") unless thread["line"].nil? || thread["line"].is_a?(Integer)
      end

      def validate_comments!(ids)
        checks.fail!("feedback thread comment_ids must be a non-empty array") unless ids.is_a?(Array) && ids.any?
        ids.each { |id| checks.identity!(id, label: "feedback thread comment identity") }
        checks.fail!("feedback thread contains duplicate comment identities") unless ids.uniq == ids
      end
    end
  end
end
