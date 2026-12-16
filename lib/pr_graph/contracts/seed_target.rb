# frozen_string_literal: true

module PrGraph
  module Contracts
    class SeedTarget
      TARGET_KEYS = %w[kind locator].freeze
      PLAN_TARGETS = %w[local review_app staging].freeze

      def initialize(checks:)
        @checks = checks
      end

      def validate!(target)
        checks.exact_keys!(target, fields: TARGET_KEYS, label: "seed target")
        checks.fail!("seed target kind is invalid") unless PLAN_TARGETS.include?(target["kind"])
        checks.identity!(target["locator"], label: "seed target locator")
      end

      private

      attr_reader :checks
    end
  end
end
