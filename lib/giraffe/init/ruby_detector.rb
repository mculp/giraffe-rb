# frozen_string_literal: true

module Giraffe
  class Init
    # Detects Ruby and Rails test, spec, lint, and version conventions in a repository.
    class RubyDetector
      MINITEST_GLOB = "Dir.glob('test/**/*_test.rb').sort.each { |f| require File.expand_path(f) }"

      def self.detect(dir) = new(dir).detect

      def initialize(dir) = @dir = dir

      def detect
        return unless ruby_repo?
        {"stack" => rails? ? "rails" : "ruby", "checks" => detect_checks, "lint" => detect_lint,
         "spec_command" => detect_spec_command, "ruby_version" => detect_ruby_version}.compact
      end

      private

      attr_reader :dir

      def ruby_repo?
        %w[Gemfile bin/rails bin/test].any? { |rel| file?(rel) } ||
          glob("*.gemspec").any? || ruby_tests_present?
      end

      def ruby_tests_present?
        glob("spec/**/*_spec.rb").any? || glob("test/**/*_test.rb").any? || glob("tests/**/*_test.rb").any?
      end

      def rails?
        executable?("bin/rails") || (file?("Gemfile") && read_text("Gemfile").match?(/['"]rails['"]/))
      end

      def detect_checks
        return [["bin/test"]] if executable?("bin/test")
        return [["bin/rails", "test"]] if executable?("bin/rails") && dir?("test")
        return [bundle_prefix + ["rspec"]] if dir?("spec")
        minitest_checks
      end

      def minitest_checks
        return [bundle_prefix + %w[rake test]] if dir?("test") && file?("Rakefile")
        return [bundle_prefix + ["ruby", "-Itest", "-e", MINITEST_GLOB]] if dir?("test")
        return [["ruby", "-Itests", "-e", MINITEST_GLOB.gsub("test/", "tests/")]] if glob("tests/**/*_test.rb").any?
        []
      end

      def detect_spec_command
        return bundle_prefix + ["rspec", "{spec}:{line}"] if dir?("spec")
        return ["bin/rails", "test", "{spec}:{line}"] if executable?("bin/rails") && dir?("test")
        return bundle_prefix + ["ruby", "-Itest", "{spec}"] if dir?("test")
        return ["ruby", "-Itests", "{spec}"] if glob("tests/**/*_test.rb").any?
        nil
      end

      def detect_lint
        return [bundle_prefix + ["sandi"]] if sandi_configured?
        return [bundle_prefix + ["rubocop"]] if file?(".rubocop.yml")
        []
      end

      def sandi_configured?
        file?(".sandi-baseline.json") || (file?(".rubocop.yml") && read_text(".rubocop.yml").include?("sandi"))
      end

      def detect_ruby_version
        return read_text(".ruby-version").strip.then { |v| v unless v.empty? } if file?(".ruby-version")
        return tool_versions_ruby if file?(".tool-versions")
        mise_ruby if file?("mise.toml")
      end

      def tool_versions_ruby
        read_text(".tool-versions")[/^ruby\s+(\S+)/, 1]
      end

      def mise_ruby
        read_text("mise.toml")[/^ruby\s*=\s*["']([^"']+)["']/, 1]
      end

      def bundle_prefix = file?("Gemfile") ? %w[bundle exec] : []
      def path(rel) = File.join(dir, rel)
      def file?(rel) = File.file?(path(rel))
      def dir?(rel) = File.directory?(path(rel))
      def executable?(rel) = file?(rel) && File.executable?(path(rel))
      def glob(pattern) = Dir.glob(File.join(dir, pattern))
      def read_text(rel) = File.read(path(rel), encoding: Encoding::UTF_8).scrub
    end
  end
end
