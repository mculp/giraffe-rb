# frozen_string_literal: true

require_relative "../logs/event_log"

module PrGraph
  module Cli
    class StateStore
      REPO_ROOT = File.expand_path("../../..", __dir__)

      def self.root
        override = ENV["PR_GRAPH_STATE_ROOT"]
        return File.expand_path(override) unless override.to_s.empty?
        installed = File.join(REPO_ROOT, ".cursor-state-root")
        return File.read(installed).chomp if File.file?(installed)
        File.expand_path("~/#{product_dir}/pr-graph")
      end

      def self.product_dir = File.expand_path(__FILE__).include?("/.cursor/") ? ".cursor" : ".claude"

      def self.hook_product(payload)
        return "cursor" if payload.key?("conversation_id") || File.file?(File.join(REPO_ROOT, ".cursor-state-root"))
        product_dir.delete_prefix(".")
      end

      def self.active_path(session) = File.join(root, "active", session)

      def self.read_file(path)
        File.readlines(path, chomp: true).each_with_object({}) do |line, values|
          key, value = line.split("=", 2)
          values[key] = value if key && value
        end
      end

      def self.read_active(session, error_class: ContractError, incomplete: nil)
        raise error_class, "missing or malformed conversation identity" unless session.match?(EventLog::SESSION)
        path = active_path(session)
        raise error_class, "no active run for conversation #{session}" unless File.file?(path)
        validate_active(read_file(path), session: session, error_class: error_class, incomplete: incomplete)
      end

      def self.validate_active(state, session:, error_class:, incomplete:)
        return state if state["session"] == session && state["events"] && state["run_id"]
        raise error_class, incomplete if incomplete
        raise error_class, "active state identity mismatch" unless state["session"] == session
        raise error_class, "active state is missing events or run_id"
      end

      private_class_method :product_dir, :validate_active
    end
  end
end
