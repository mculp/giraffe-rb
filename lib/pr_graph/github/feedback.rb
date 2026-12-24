# frozen_string_literal: true

require_relative "../../../scripts/feedback_contract"
require_relative "pr_ci"
require_relative "feedback_values"
require_relative "thread_parser"
require_relative "feedback_observation"
require_relative "feedback_ledger"
require_relative "feedback_reply"

module PrGraph
  class GitHubFeedback
    class AdapterError < ContractError; end

    THREAD_QUERY = GitHub::ThreadQueries::THREAD_QUERY
    OPEN_THREADS_QUERY = GitHub::ThreadQueries::OPEN_THREADS_QUERY

    def initialize(runner: CommandRunner.new, clock: -> { Time.now.utc }, contract: FeedbackContract.new, author_policy_path: nil)
      authors = GitHub::FeedbackAuthors.load(author_policy_path)
      transport = GitHub::Transport.new(runner)
      @threads = GitHub::ThreadParser.new(transport, authors: authors)
      @observations = GitHub::FeedbackObservation.new(transport, threads: threads, authors: authors, contract: contract)
      @reply, @clock = GitHub::FeedbackReply.new(transport), clock
    end

    def reconcile(**input)
      request = GitHub::FeedbackObservation::Request.new(**{previous: nil, decisions: nil}.merge(input))
      observations.reconcile(request) { clock.call.utc.iso8601(6) }
    rescue KeyError, JSON::ParserError => error
      raise AdapterError, "malformed GitHub feedback response: #{error.message}"
    end

    def review_threads(**target)
      pull, extra = GitHub::FeedbackValues.pull_from(target)
      raise ArgumentError, "unknown keywords: #{extra.keys.join(', ')}" if extra.any?
      threads.open(pull)
    rescue KeyError, JSON::ParserError => error
      raise AdapterError, "malformed GitHub review thread response: #{error.message}"
    end

    def reply_to_feedback(item:, **input)
      pull, message = GitHub::FeedbackValues.pull_from(input)
      reply.send_to(pull, item: item, message: message)
    rescue KeyError, JSON::ParserError => error
      raise AdapterError, "malformed GitHub reply response: #{error.message}"
    end

    def resolve_thread(item:, **target)
      GitHub::FeedbackValues.pull_from(target)
      reply.resolve(item)
    rescue KeyError, JSON::ParserError => error
      raise AdapterError, "malformed GitHub review thread response: #{error.message}"
    end

    private

    attr_reader :threads, :observations, :reply, :clock
  end
end
