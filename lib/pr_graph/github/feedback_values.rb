# frozen_string_literal: true

require "digest"
require "json"
require "time"

module PrGraph
  module GitHub
    module FeedbackValues
      def self.pull(repo, number:)
        fail!("repository must be owner/name") unless repo.to_s.match?(PrCiContract::REPOSITORY_NAME)
        parsed = Integer(number, exception: false)
        fail!("PR number is invalid") unless parsed&.positive?
        Pull.new(repo, parsed)
      end

      def self.pull_from(input)
        repo = input.fetch(:repo) { raise ArgumentError, "missing keyword: :repo" }
        number = input.fetch(:pr_number) { raise ArgumentError, "missing keyword: :pr_number" }
        [pull(repo, number: number), input.except(:repo, :pr_number)]
      end

      def self.identity!(value, label:)
        fail!("#{label} is missing") unless value.is_a?(String) && !value.empty? && !value.match?(/[\r\n]/)
        value
      end

      def self.pattern!(value, label:, pattern:)
        fail!("#{label} is invalid") unless value.to_s.match?(pattern)
      end

      def self.timestamp!(value, label:)
        parsed = Time.iso8601(value.to_s)
        fail!("#{label} must be UTC") unless parsed.utc_offset.zero? && value.end_with?("Z")
      rescue ArgumentError
        fail!("#{label} is invalid")
      end

      def self.digest(value) = Digest::SHA256.hexdigest(JSON.generate(canonical(value)))

      def self.canonical(value)
        case value
        when Hash then value.keys.sort.to_h { |key| [key, canonical(value[key])] }
        when Array then value.map { |item| canonical(item) }
        else value
        end
      end

      def self.fail!(message) = raise(GitHubFeedback::AdapterError, message)

      private_class_method :canonical
    end

    class FeedbackAuthors
      DEFAULT_PATH = File.expand_path("../../../references/automated-feedback-authors-v1.json", __dir__)
      BY_TYPE = {"Bot" => "automated", "User" => "human"}.freeze

      def self.load(path)
        new(JSON.parse(File.read(path || DEFAULT_PATH)))
      rescue JSON::ParserError => error
        FeedbackValues.fail!("invalid automated feedback author policy: #{error.message}")
      end

      def initialize(policy)
        @policy = policy
        validate!
        @identities = policy.fetch("authors").map { |author| identity(author) }
      end

      def version = policy.fetch("author_policy_version")

      def classify(author)
        id = author && (author.fetch("node_id", nil) || author["id"])
        login = author && author["login"]
        type = author && (author.fetch("type", nil) || author["__typename"])
        {"id" => id, "login" => login, "type" => type, "classification" => classification(Identity.new(id, login, type))}
      end

      private

      Identity = Data.define(:id, :login, :type) do
        def complete? = [id, login].all? { |value| value.is_a?(String) && !value.empty? }
      end

      attr_reader :policy, :identities

      def identity(author)
        FeedbackValues.fail!("automated feedback author policy entry is invalid") unless author.is_a?(Hash) && author.keys.sort == %w[id login type]
        %w[id login type].each { |field| FeedbackValues.identity!(author[field], label: "automated feedback author #{field}") }
        Identity.new(*author.values_at("id", "login", "type"))
      end

      def validate!
        FeedbackValues.fail!("automated feedback author policy is invalid") unless valid_policy?
        ids = policy.fetch("authors").map { |author| identity(author) }
        FeedbackValues.fail!("duplicate automated feedback author") if ids.uniq.length != ids.length
      end

      def valid_policy?
        return false unless policy.is_a?(Hash) && policy.keys.sort == %w[author_policy_version authors]
        version.is_a?(Integer) && version.positive? && policy["authors"].is_a?(Array) && policy["authors"].any?
      end

      # GitHub App bots have complete Bot identities. The allowlist covers automation using User accounts.
      def classification(author)
        return "automated" if identities.include?(author)
        author.complete? ? BY_TYPE.fetch(author.type, "unknown") : "unknown"
      end
    end
  end
end
