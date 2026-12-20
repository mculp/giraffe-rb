# frozen_string_literal: true

require_relative "node_test_files"

module Giraffe
  class Init
    # Detects Orca plugin repositories (orca-plugin.json at the root) and proposes their checks.
    class OrcaPluginDetector
      ORCA_CHECKS = [%w[orca plugin validate .], %w[orca plugin test . --json]].freeze

      def self.detect(dir, env: ENV) = new(dir, env: env).detect

      def initialize(dir, env:)
        @dir = dir
        @env = env
      end

      def detect
        return unless file?("orca-plugin.json")
        {"stack" => "orca_plugin", "checks" => detect_checks, "lint" => [], "spec_command" => spec_command}.compact
      end

      private

      attr_reader :dir, :env

      def detect_checks
        return [["bin/test"]] if executable?(path("bin/test"))
        return ORCA_CHECKS.map(&:dup) if on_path?("orca")
        plain_node? ? [%w[node --test]] : []
      end

      def spec_command = plain_node? ? %w[node --test {spec}] : nil
      def plain_node? = @plain_node ||= NodeTestFiles.for(dir).plain?
      def path(rel) = File.join(dir, rel)
      def file?(rel) = File.file?(path(rel))
      def executable?(full) = File.file?(full) && File.executable?(full)

      def on_path?(bin)
        env["PATH"].to_s.split(File::PATH_SEPARATOR).any? { |entry| executable?(File.join(entry, bin)) }
      end
    end
  end
end
