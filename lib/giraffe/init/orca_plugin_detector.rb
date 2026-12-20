# frozen_string_literal: true

require_relative "node_test_files"
require_relative "node_detector"

module Giraffe
  class Init
    # Detects Orca plugin repositories, which are marked by orca-plugin.json at the root.
    class OrcaPluginDetector
      ORCA_CHECKS = [%w[orca plugin validate .], %w[orca plugin test . --json]].freeze

      def self.detect(dir, env:) = new(dir, env: env).detect

      def initialize(dir, env:)
        @dir, @env = dir, env
        @tests = NodeTestFiles.new(dir)
      end

      def detect
        return unless File.file?(File.join(dir, "orca-plugin.json"))
        {"stack" => "orca_plugin", "checks" => checks, "lint" => [],
         "spec_command" => tests.plain? ? ["node", "--test", "{spec}"] : nil}.compact
      end

      private

      attr_reader :dir, :env, :tests

      def checks
        return [["bin/test"]] if executable?(File.join(dir, "bin/test"))
        return ORCA_CHECKS.map(&:dup) if orca_on_path?
        tests.plain? ? [["node", "--test"]] : package_checks
      end

      # Keep the package.json test script when no Orca-specific check is safe.
      def package_checks
        found = NodeDetector.detect(dir)&.fetch("checks", nil) || []
        found == [["node", "--test"]] ? [] : found
      end

      def orca_on_path?
        env["PATH"].to_s.split(File::PATH_SEPARATOR).any? { |entry| executable?(File.join(entry, "orca")) }
      end

      def executable?(path) = File.file?(path) && File.executable?(path)
    end
  end
end
