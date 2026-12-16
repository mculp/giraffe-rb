# frozen_string_literal: true

require "json"
require_relative "../coordinator/coordinator"

module PrGraph
  module Cli
    # Builds coordinator command value objects from parsed CLI options.
    class CoordinateRequests
      def self.wake_transition(kind, state:, wake_id:)
        Coordinator::WakeTransition.new(kind: kind, state: state, wake_id: wake_id)
      end

      def self.completion(options)
        publication = Coordinator::Publication.new(pr: options[:pr], candidate_sha: options[:candidate_sha])
        disposition = read_json_file(options[:disposition_path], label: "outcome disposition")
        Coordinator::Completion.new(findings: options.fetch(:findings, 0), publication: publication,
                                    disposition: disposition, cancel_live_wakes: options.fetch(:cancel_live_wakes, false))
      end

      def self.failure(options)
        Coordinator::Failure.new(reason: options.fetch(:reason), findings: options.fetch(:findings, 1),
                                 failure_id: options.fetch(:failure_id), revision: options.fetch(:revision))
      end

      def self.replacement(stale, replacement:, reason:)
        Coordinator::Replacement.new(stale: stale, replacement: replacement, reason: reason)
      end

      def self.read_json_file(path, label:)
        return nil unless path
        JSON.parse(File.read(path))
      rescue JSON::ParserError => error
        raise Coordinator::CoordinatorError, "invalid #{label} JSON: #{error.message}"
      end

      private_class_method :read_json_file
    end
  end
end
