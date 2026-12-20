# frozen_string_literal: true

require_relative "node_test_files"

module Giraffe
  class Init
    # Detects Node ESM repositories that have no package.json and no Ruby or other-language markers.
    class PackagelessNodeDetector
      BLOCKING_FILES = %w[package.json orca-plugin.json Gemfile bin/rails go.mod Cargo.toml pyproject.toml
        pytest.ini setup.py requirements.txt].freeze
      BLOCKING_GLOBS = %w[*.gemspec spec/**/*_spec.rb test/**/*_test.rb tests/**/*_test.rb tests/**/*.py].freeze
      SKIPPED = %w[node_modules .git].freeze

      def self.detect(*args) = new(args.first).detect

      def initialize(dir) = @dir = dir

      def detect
        return if blocked? || !(tests.present? || mjs?)
        {"stack" => "node", "checks" => detect_checks, "lint" => [],
         "spec_command" => tests.present? ? ["node", "--test", "{spec}"] : nil}.compact
      end

      private

      attr_reader :dir

      def detect_checks
        return [["bin/test"]] if executable_bin_test?
        tests.present? ? [%w[node --test]] : []
      end

      def blocked?
        BLOCKING_FILES.any? { |rel| File.file?(File.join(dir, rel)) } ||
          BLOCKING_GLOBS.any? { |pat| Dir.glob(File.join(dir, pat)).any? }
      end

      def mjs?
        Dir.glob(File.join(dir, "**/*.mjs")).any? { |f| (f.delete_prefix(dir).split(File::SEPARATOR) & SKIPPED).empty? }
      end

      def tests = @tests ||= NodeTestFiles.new(dir)

      def executable_bin_test?
        file = File.join(dir, "bin", "test")
        File.file?(file) && File.executable?(file)
      end
    end
  end
end
