# frozen_string_literal: true

require_relative "node_detector"

module Giraffe
  class Init
    # Detects Orca plugin repositories (orca-plugin.json at the root), which win over Ruby helpers.
    class OrcaPluginDetector
      ORCA_CHECKS = [%w[orca plugin validate .], %w[orca plugin test . --json]].freeze

      def self.detect(dir, orca_available: false) = new(dir, orca_available: orca_available).detect

      def initialize(dir, orca_available: false)
        @dir, @orca_available = dir, orca_available
      end

      def detect
        return unless File.file?(File.join(dir, "orca-plugin.json"))
        {"stack" => "orca_plugin", "checks" => checks, "lint" => [],
         "spec_command" => spec_command}.compact
      end

      private

      attr_reader :dir, :orca_available

      def checks
        return [["bin/test"]] if executable_bin_test?
        return ORCA_CHECKS.map(&:dup) if orca_available
        node_test_files? ? [%w[node --test]] : []
      end

      def spec_command = node_test_files? ? ["node", "--test", "{spec}"] : nil

      def executable_bin_test?
        path = File.join(dir, "bin/test")
        File.file?(path) && File.executable?(path)
      end

      def node_test_files?
        NodeDetector::NODE_TEST_GLOBS.any? { |pat| Dir.glob(File.join(dir, pat)).any? }
      end
    end
  end
end
