# frozen_string_literal: true

require_relative "node_test_files"

module Giraffe
  class Init
    # Detects Orca plugin repositories (orca-plugin.json at the root) and their checks.
    class OrcaPluginDetector
      ORCA_CHECKS = [%w[orca plugin validate .], %w[orca plugin test . --json]].freeze

      def self.detect(*args) = new(args).detect

      def initialize((dir, path_check))
        @dir, @path_check = dir, path_check
      end

      def detect
        return unless File.file?(File.join(dir, "orca-plugin.json"))
        {"stack" => "orca_plugin", "checks" => detect_checks, "lint" => [],
         "spec_command" => spec_command}.compact
      end

      private

      attr_reader :dir, :path_check

      def detect_checks
        return [["bin/test"]] if executable_bin_test?
        return ORCA_CHECKS.map(&:dup) if path_check.call("orca")
        return [%w[node --test]] if plain?
        []
      end

      def spec_command = plain? ? ["node", "--test", "{spec}"] : nil

      def plain? = @plain ||= NodeTestFiles.new(dir).plain?

      def executable_bin_test?
        file = File.join(dir, "bin", "test")
        File.file?(file) && File.executable?(file)
      end
    end
  end
end
