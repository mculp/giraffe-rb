# frozen_string_literal: true

require_relative "node_detector"

module Giraffe
  class Init
    # Detects package.json-less Node ESM repositories before RubyDetector can claim a bare bin/test.
    class NodeEsmDetector
      RUBY_FILES = %w[Gemfile *.gemspec bin/rails].freeze
      RUBY_GLOBS = %w[spec/**/*_spec.rb test/**/*_test.rb tests/**/*_test.rb].freeze
      OTHER_FILES = %w[go.mod Cargo.toml pyproject.toml pytest.ini setup.py requirements.txt].freeze
      OTHER_GLOBS = %w[tests/**/*.py].freeze
      EXCLUDED = %w[package.json orca-plugin.json].freeze

      def self.detect(dir) = new(dir).detect

      def initialize(dir) = @dir = dir

      def detect
        return unless candidate?
        {"stack" => "node", "checks" => checks, "lint" => [],
         "spec_command" => spec_command}.compact
      end

      private

      attr_reader :dir

      def candidate?
        EXCLUDED.none? { |rel| File.file?(File.join(dir, rel)) } && !ruby_markers? && !other_markers? &&
          (glob?("**/*.mjs", skip_modules: true) || node_test_files?)
      end

      def ruby_markers?
        (RUBY_FILES + RUBY_GLOBS).any? { |pat| glob?(pat) }
      end

      def other_markers?
        (OTHER_FILES + OTHER_GLOBS).any? { |pat| glob?(pat) }
      end

      def checks
        return [["bin/test"]] if executable_bin_test?
        node_test_files? ? [%w[node --test]] : []
      end

      def spec_command = node_test_files? ? ["node", "--test", "{spec}"] : nil

      def executable_bin_test?
        path = File.join(dir, "bin/test")
        File.file?(path) && File.executable?(path)
      end

      def node_test_files? = NodeDetector::NODE_TEST_GLOBS.any? { |pat| glob?(pat) }

      def glob?(pattern, skip_modules: false)
        Dir.glob(File.join(dir, pattern)).any? { |hit| !(skip_modules && hit.include?("/node_modules/")) }
      end
    end
  end
end
