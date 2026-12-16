# frozen_string_literal: true

module Giraffe
  module Items
    # Resolves deterministic ownership labels for Giraffe core stages and workflow gates.
    class Owner
      STAGE_ROLES = {
        "TRIAGE" => "triage",
        "INVESTIGATE" => "investigator",
        "REPRODUCE" => "reproducer",
        "PLAN" => "planner",
        "BUILD" => "builder",
        "VERIFY" => "verifier",
        "PUBLISH" => "publisher"
      }.freeze

      def initialize(run:, config: nil)
        @run, @config = run, config
      end

      def for(node, question: nil)
        return human_owner(node) if human_node?(node, question: question)
        return "giraffe:tool (#{node['tool']})" if node["kind"] == "tool"
        return "giraffe:engine" if engine_node?(node)
        model_owner(node)
      end

      private

      attr_reader :run, :config

      def human_node?(node, question:)
        %w[approval question].include?(node["kind"]) || !question.nil?
      end

      def human_owner(node)
        actor = Array(node["attempts"]).reverse_each.filter_map { |row| row["actor"] }.first
        actor.to_s.empty? ? "human" : "human (#{actor})"
      end

      def engine_node?(node)
        node["kind"] == "check" || (node["kind"].nil? && !STAGE_ROLES.key?(node["id"]))
      end

      def model_owner(node)
        role = node["kind"] == "review" ? "reviewer" : STAGE_ROLES.fetch(node["id"], "engine")
        model = model_for(node["id"])
        model ? "giraffe:#{role} (#{model})" : "giraffe:#{role}"
      end

      def model_for(id)
        return nil unless config
        config.data.dig("models", id.downcase) || config["model"]
      end
    end
  end
end
