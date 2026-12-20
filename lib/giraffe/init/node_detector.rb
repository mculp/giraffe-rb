# frozen_string_literal: true

require "json"

module Giraffe
  class Init
    # Detects Node.js and TypeScript package manager, scripts, lint, and spec commands.
    class NodeDetector
      NPM_PLACEHOLDER = "Error: no test specified"
      NODE_TEST_GLOBS = %w[test/**/*.test.* tests/**/*.test.* *.test.js *.test.mjs *.test.cjs].freeze

      def self.detect(dir) = new(dir).detect

      def initialize(dir) = @dir = dir

      def detect
        return unless file?("package.json")
        @pkg, @pm = parse_package_json, detect_package_manager
        {"stack" => typescript? ? "typescript" : "node", "package_manager" => pm,
         "checks" => detect_checks, "lint" => detect_lint, "spec_command" => detect_spec_command}.compact
      end

      private

      attr_reader :dir, :pkg, :pm

      def parse_package_json
        parsed = JSON.parse(File.read(path("package.json"), encoding: Encoding::UTF_8))
        parsed.is_a?(Hash) ? parsed : {}
      rescue JSON::ParserError, SystemCallError
        {}
      end

      def detect_package_manager
        return "pnpm" if file?("pnpm-lock.yaml")
        return "yarn" if file?("yarn.lock")
        return "bun" if file?("bun.lockb") || file?("bun.lock")
        "npm"
      end

      def typescript?
        file?("tsconfig.json") || all_deps.key?("typescript")
      end

      def detect_checks
        return [test_script_argv] if valid_test_script?
        return [["node", "--test"]] if node_test_files?
        []
      end

      def test_script_argv
        return ["node", "--test"] if test_script.strip == "node --test"
        pm == "bun" ? %w[bun run test] : [pm, "test"]
      end

      def detect_lint
        %w[lint typecheck].filter_map { |name| [pm, "run", name] if script?(name) }
      end

      def detect_spec_command
        return exec_cmd("vitest", "run", "{spec}") if uses_runner?("vitest")
        return exec_cmd("jest", "{spec}") if uses_runner?("jest")
        return ["node", "--test", "{spec}"] if node_test_runner?
        nil
      end

      def uses_runner?(name)
        test_script.include?(name) || all_deps.key?(name)
      end

      def node_test_runner?
        test_script.include?("node --test") || (!valid_test_script? && node_test_files?)
      end

      def exec_cmd(bin, *rest)
        return ["pnpm", "exec", bin, *rest] if pm == "pnpm"
        return ["yarn", bin, *rest] if pm == "yarn"
        return ["bun", "x", bin, *rest] if pm == "bun"
        ["npx", bin, *rest]
      end

      def scripts = pkg["scripts"].is_a?(Hash) ? pkg["scripts"] : {}
      def script?(name) = scripts[name].is_a?(String) && !scripts[name].strip.empty?
      def test_script = scripts["test"].to_s
      def valid_test_script? = script?("test") && !test_script.include?(NPM_PLACEHOLDER)
      def all_deps = hash_field("dependencies").merge(hash_field("devDependencies"))
      def hash_field(key) = pkg[key].is_a?(Hash) ? pkg[key] : {}
      def node_test_files? = NODE_TEST_GLOBS.any? { |pat| Dir.glob(File.join(dir, pat)).any? }
      def path(rel) = File.join(dir, rel)
      def file?(rel) = File.file?(path(rel))
    end
  end
end
