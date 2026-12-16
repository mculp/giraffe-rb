# frozen_string_literal: true

module PrGraph
  module Contracts
    class SeedCleanup
      CLEANUP_KEYS = %w[actions required residuals status].freeze
      CLEANUP_ACTION_KEYS = %w[identity instruction kind status].freeze
      CLEANUP_STATUSES = %w[not_required available restored incomplete unknown].freeze
      ACTION_STATUSES = %w[not_needed pending rolled_back restored failed unknown].freeze

      def initialize(checks:)
        @checks = checks
      end

      def validate!(cleanup)
        checks.exact_keys!(cleanup, fields: CLEANUP_KEYS, label: "seed cleanup")
        validate_fields!(cleanup)
        cleanup["residuals"].each { |value| checks.identity!(value, label: "seed cleanup residual") }
        cleanup["actions"].each { |action| validate_action!(action) }
      end

      def validate_state!(cleanup, status:)
        case status
        when "prepared", "running", "no_op" then validate_unexecuted!(cleanup)
        when "succeeded" then validate_succeeded!(cleanup)
        else validate_incomplete!(cleanup, status: status)
        end
      end

      private

      attr_reader :checks

      def validate_fields!(cleanup)
        checks.fail!("seed cleanup required must be boolean") unless [true, false].include?(cleanup["required"])
        checks.fail!("seed cleanup status is invalid") unless CLEANUP_STATUSES.include?(cleanup["status"])
        checks.array!(cleanup["actions"], label: "seed cleanup actions")
        checks.array!(cleanup["residuals"], label: "seed cleanup residuals")
      end

      def validate_action!(action)
        checks.exact_keys!(action, fields: CLEANUP_ACTION_KEYS, label: "seed cleanup action")
        %w[identity instruction kind].each { |field| checks.identity!(action[field], label: "seed cleanup action #{field}") }
        checks.fail!("seed cleanup action status is invalid") unless ACTION_STATUSES.include?(action["status"])
      end

      def pending?(cleanup)
        cleanup.fetch("actions").any? { |action| action["status"] == "pending" }
      end

      def validate_incomplete!(cleanup, status:)
        return validate_failed!(cleanup) if status == "failed"

        validate_uncertain!(cleanup) if status == "uncertain"
      end

      def validate_unexecuted!(cleanup)
        expected = {"required" => false, "status" => "not_required", "actions" => [], "residuals" => []}
        checks.fail!("unexecuted seed cleanup state is inconsistent") unless cleanup == expected
      end

      def validate_succeeded!(cleanup)
        pending = pending?(cleanup)
        checks.fail!("successful seed cleanup requirement is inconsistent") unless cleanup["required"] == pending
        expected = pending ? "available" : "not_required"
        checks.fail!("successful seed cleanup status is inconsistent") unless cleanup["status"] == expected
        checks.fail!("successful seed cannot contain cleanup residuals") if cleanup["residuals"].any?
      end

      def validate_failed!(cleanup)
        checks.fail!("failed seed cannot leave planned cleanup pending") if pending?(cleanup) || cleanup["required"]
        checks.fail!("failed seed cleanup status is inconsistent") unless cleanup["status"] == failed_status(cleanup)
      end

      def failed_status(cleanup)
        return "incomplete" if cleanup["residuals"].any?

        cleanup["actions"].any? ? "restored" : "not_required"
      end

      def validate_uncertain!(cleanup)
        checks.fail!("uncertain seed must require reconciliation") unless cleanup["required"] && cleanup["status"] == "unknown"
        checks.fail!("uncertain seed must report a residual") if cleanup["residuals"].empty?
      end
    end
  end
end
