# frozen_string_literal: true

require "pathname"

module Giraffe
  class Init
    # Computes a relative out-of-tree runs_dir and guidance warning for Orca plugin repositories.
    class OrcaRunsDir
      CONTAINER = ".giraffe-runs"
      FALLBACK_SLUG = "orca-plugin"

      def self.relative_path(dir:, config_path:) = new(dir: dir, config_path: config_path).relative_path
      def self.warnings(detected)
        return [] unless detected["stack"] == "orca_plugin"
        hint = detected["suggested_runs_dir"] ? " (e.g. #{detected['suggested_runs_dir']})" : ""
        ["Orca plugin detected: keep runs_dir outside the plugin checkout#{hint} so runs do not " \
         "trigger Orca dev-watcher hot-reloads or push the directory past the 50 MB inspect limit."]
      end

      def initialize(dir:, config_path:)
        @dir = File.expand_path(dir)
        @config_dir = File.dirname(File.expand_path(config_path))
      end

      def relative_path
        parent = File.dirname(dir)
        return nil if parent == dir
        target = File.join(parent, CONTAINER, safe_slug)
        Pathname.new(target).relative_path_from(Pathname.new(config_dir)).to_s
      end

      private

      attr_reader :dir, :config_dir

      def safe_slug
        cleaned = File.basename(dir).downcase.gsub(/[^a-z0-9._-]+/, "-").gsub(/\A[-.]+|[-.]+\z/, "")
        cleaned.empty? ? FALLBACK_SLUG : cleaned
      end
    end
  end
end
