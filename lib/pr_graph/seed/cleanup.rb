# frozen_string_literal: true

module PrGraph
  module Seed
    class Cleanup
      def self.none = {"required" => false, "status" => "not_required", "actions" => [], "residuals" => []}

      def self.unknown
        {"required" => true, "status" => "unknown", "actions" => [], "residuals" => ["remote mutation state is unknown; inspect the target before retrying"]}
      end

      def self.unconfirmed_success(manifest)
        cleanup = manifest.fetch("cleanup")
        cleanup.merge!("status" => "unknown", "required" => true)
        cleanup["residuals"] << "runner exited nonzero after remote mutations succeeded"
        cleanup["actions"].each { |action| action["status"] = "unknown" if action["status"] == "pending" }
        manifest.merge("status" => "uncertain", "error" => PlanManifest.error_record("RunnerExit", message: "runner exited nonzero after reporting success"))
      end

      def initialize(previous) = @previous = previous

      def preserve(current)
        return current unless same_run?(current)
        restore_mutations(current)
        mark_available(current.fetch("cleanup"))
        current
      end

      private

      attr_reader :previous

      def mark_available(cleanup)
        cleanup.merge!("required" => true, "status" => "available") if cleanup.fetch("actions").any? { |action| action["status"] == "pending" }
      end

      def same_run?(current)
        keys = %w[run_id candidate_sha script_sha256]
        previous && previous["status"] == "succeeded" && previous.values_at(*keys) == current.values_at(*keys)
      end

      def restore_mutations(current)
        prior = previous.fetch("scenarios").flat_map { |scenario| mutations(scenario) }.to_h
        actions = Array(previous.dig("cleanup", "actions")).to_h { |action| [action.values_at("kind", "identity"), action] }
        current.fetch("scenarios").flat_map { |scenario| mutations(scenario) }.each do |key, mutation|
          restore(mutation, original: prior[key], prior_actions: actions, current_actions: current.dig("cleanup", "actions"))
        end
      end

      def mutations(scenario)
        scenario.fetch("mutations").map { |mutation| [[scenario.fetch("id"), *mutation.values_at("kind", "identity")], mutation] }
      end

      def restore(mutation, original:, prior_actions:, current_actions:)
        return unless original && original["changed"]
        mutation.merge!(original.slice("action", "created", "previous", "cleanup")).merge!("changed" => true)
        key = mutation.values_at("kind", "identity")
        action = current_actions.find { |candidate| candidate.values_at("kind", "identity") == key }
        action.merge!("instruction" => prior_actions.fetch(key)["instruction"], "status" => "pending") if action && prior_actions.key?(key)
      end
    end
  end
end
