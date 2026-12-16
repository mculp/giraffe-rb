# frozen_string_literal: true

module PrGraph
  module Contracts
    class ManifestArtifact
      def initialize(manifest, label:, checks:)
        @manifest = manifest
        @label = label
        @checks = checks
      end

      def validate!(artifact)
        return unless artifact

        checks.fail!("#{label} artifact candidate does not match its content") unless artifact["candidate_sha"] == manifest["candidate_sha"]
        checks.fail!("#{label} artifact input SHA does not match its content") unless artifact["input_sha"] == manifest["candidate_sha"]
        checks.fail!("#{label} artifact wake does not match its content") unless artifact["wake_id"] == manifest["wake_id"]
      end

      private

      attr_reader :manifest, :label, :checks
    end
  end
end
