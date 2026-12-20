# frozen_string_literal: true

require "pathname"
require_relative "orca_plugin_detector"
require_relative "node_esm_detector"
require_relative "ruby_detector"
require_relative "node_detector"
require_relative "other_detectors"

module Giraffe
  class Init
    # Inspects a local repository to infer stack, checks, spec_command, lint, docs, and runner availability.
    class StackDetector
      DOC_CANDIDATES = %w[AGENTS.md CLAUDE.md README.md CONTRIBUTING.md].freeze
      MAX_DOC_BYTES = 64 * 1024

      def self.detect_commands(dir, env: ENV) = new(dir, env: env).commands

      def initialize(dir, env: ENV)
        @dir, @env = File.expand_path(dir), env
      end

      def commands
        return {"stack" => "unknown", "checks" => [], "lint" => []} unless File.directory?(dir)
        detected || {"stack" => "unknown", "checks" => [], "lint" => []}
      end

      def instructions(relative_to:)
        return [] unless File.directory?(dir)
        base = Pathname.new(File.expand_path(relative_to))
        DOC_CANDIDATES.filter_map { |name| relative_doc(name, base: base) }
      end

      def runner_info
        found = %w[claude codex].select { |bin| on_path?(bin) }
        {"runner" => "claude", "available_runners" => found, "runner_note" => runner_note(found)}
      end

      private

      attr_reader :dir, :env

      def detected
        OrcaPluginDetector.detect(dir, env: env) || NodeEsmDetector.detect(dir, env: env) ||
          RubyDetector.detect(dir) || NodeDetector.detect(dir) || OtherDetectors.detect(dir)
      end

      def relative_doc(name, base:)
        full = File.join(dir, name)
        return unless File.file?(full) && File.size(full) <= MAX_DOC_BYTES
        Pathname.new(full).relative_path_from(base).to_s
      end

      def runner_note(found)
        return "claude found on PATH" if found.include?("claude")
        return "codex found on PATH; defaulting config runner to claude" if found.include?("codex")
        "neither claude nor codex found on PATH; defaulting to claude"
      end

      def on_path?(bin)
        env["PATH"].to_s.split(File::PATH_SEPARATOR).any? { |entry| executable?(File.join(entry, bin)) }
      end

      def executable?(path) = File.file?(path) && File.executable?(path)
    end
  end
end
