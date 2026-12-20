# frozen_string_literal: true

require_relative "node_test_files"

module Giraffe
  class Init
    # Detects package.json-less Node ESM repositories when no other stack's markers are present.
    class NodeEsmDetector
      BLOCKING_FILES = %w[package.json orca-plugin.json Gemfile bin/rails go.mod Cargo.toml
        pyproject.toml pytest.ini setup.py requirements.txt].freeze
      BLOCKING_GLOBS = %w[*.gemspec spec/**/*_spec.rb test/**/*_test.rb tests/**/*_test.rb tests/**/*.py].freeze
      SKIPPED_DIRS = %w[node_modules .git].freeze

      def self.detect(dir) = new(dir).detect

      def initialize(dir) = @dir = dir

      def detect
        return if blocked? || !node_esm?
        {"stack" => "node", "checks" => detect_checks, "lint" => [], "spec_command" => spec_command}.compact
      end

      private

      attr_reader :dir

      def blocked? = BLOCKING_FILES.any? { |rel| file?(rel) } || BLOCKING_GLOBS.any? { |pat| glob(pat).any? }
      def node_esm? = tests.any? || mjs_files?

      def detect_checks
        return [["bin/test"]] if file?("bin/test") && File.executable?(path("bin/test"))
        tests.any? ? [%w[node --test]] : []
      end

      def spec_command = tests.any? ? %w[node --test {spec}] : nil
      def tests = @tests ||= NodeTestFiles.for(dir)

      def mjs_files?
        glob("**/*.mjs").any? { |f| !f.delete_prefix(File.join(dir, "")).split("/").intersect?(SKIPPED_DIRS) }
      end

      def path(rel) = File.join(dir, rel)
      def file?(rel) = File.file?(path(rel))
      def glob(pattern) = Dir.glob(File.join(dir, pattern))
    end
  end
end
