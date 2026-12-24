# frozen_string_literal: true

require_relative "context_writers"
require_relative "errors"

module Giraffe
  # The keys a repository sets to opt in to the conditional steps after Publish: proof_command names the proof VALIDATE
  # runs, review_app_command the deployment REVIEW-APP makes, and review_app_seed the seed script (a path in the
  # checkout) a person approves. context_writer names the store that keeps implementation notes. All are absent unless a repository opts in.
  module PostPublicationConfig
    KEYS = %w[proof_command review_app_command review_app_seed bot_reviewers bot_review_timeout
                bot_review_timeout_action context_writer].freeze

    def self.validate!(data)
      %w[proof_command review_app_command].each { |key| argv!(key: key, value: data[key]) }
      seed = data["review_app_seed"]
      raise Error, "review_app_seed must be a path inside the checkout" unless seed.nil? || path?(seed)
      ContextWriters.validate!(data["context_writer"]) unless data["context_writer"].nil?
      bot!(data)
    end

    def self.bot!(data)
      reviewers!(data["bot_reviewers"])
      timeout!(data["bot_review_timeout"])
      action!(data["bot_review_timeout_action"])
    end

    def self.argv!(key:, value:)
      return if value.nil?
      valid = value.is_a?(Array) && value.any? && value.all? { |v| v.is_a?(String) && !v.include?("\0") }
      raise Error, "#{key} must be a non-empty argument array" unless valid
    end

    def self.reviewers!(value)
      return if value.nil?
      valid = value.is_a?(Array) && value.all? { |v| v.is_a?(String) && !v.strip.empty? && !v.match?(/[\0\r\n]/) }
      raise Error, "bot_reviewers must be an array of nonempty bot login strings" unless valid
    end

    def self.timeout!(value)
      return if value.nil?
      valid = value.is_a?(Numeric) && value.positive? && value.finite?
      raise Error, "bot_review_timeout must be positive" unless valid
    end

    def self.action!(value)
      return if value.nil?
      valid = value.is_a?(String) && %w[pause continue].include?(value)
      raise Error, "bot_review_timeout_action must be \"pause\" or \"continue\"" unless valid
    end

    def self.path?(seed)
      seed.is_a?(String) && !seed.empty? && !seed.start_with?("/", "-") && !seed.split("/").include?("..")
    end
  end
end
