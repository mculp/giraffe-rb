# frozen_string_literal: true

require_relative "node_test_files"

module Giraffe
  class Init
    # Detects Node ESM repositories that have no package.json and no other stack's markers.
    class NodeEsmDetector
      OTHER_FILES = %w[orca-plugin.json package.json Gemfile bin/rails go.mod Cargo.toml pyproject.toml
        pytest.ini setup.py requirements.txt].freeze
      OTHER_GLOBS = %w[*.gemspec spec/**/*_spec.rb test/**/*_test.rb tests/**/*_test.rb tests/**/*.py].freeze

      def self.detect(dir, env: nil) = new(dir).detect

      def initialize(dir)
        @dir = dir
        @tests = NodeTestFiles.new(dir)
      end

      def detect
        return if other_stack? || !(tests.any? || tests.module_files?)
        {"stack" => "node", "checks" => checks, "lint" => [],
         "spec_command" => tests.any? ? ["node", "--test", "{spec}"] : nil}.compact
      end

      private

      attr_reader :dir, :tests

      def checks
        return [["bin/test"]] if File.file?(path("bin/test")) && File.executable?(path("bin/test"))
        tests.any? ? [["node", "--test"]] : []
      end

      def other_stack?
        OTHER_FILES.any? { |rel| File.file?(path(rel)) } || OTHER_GLOBS.any? { |pat| Dir.glob(path(pat)).any? }
      end

      def path(rel) = File.join(dir, rel)
    end
  end
end
