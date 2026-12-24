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
        hint = warning_hint(detected["suggested_runs_dir"])
        ["Orca plugin detected: keep runs_dir outside the plugin checkout#{hint} so runs do not " \
         "trigger Orca dev-watcher hot-reloads or push the directory past the 50 MB inspect limit."]
      end

      def self.warning_hint(path)
        return " (e.g. #{path})" if path
        " (the sibling directory is not writable, so set runs_dir to a writable out-of-tree path)"
      end
      private_class_method :warning_hint

      def initialize(dir:, config_path:)
        @dir = File.expand_path(dir)
        @config_dir = File.dirname(File.expand_path(config_path))
      end

      def relative_path
        parent = File.dirname(dir)
        return nil if parent == dir
        target = File.join(parent, CONTAINER, safe_slug)
        return nil unless writable_target?(target)
        Pathname.new(target).relative_path_from(Pathname.new(config_dir)).to_s
      end

      private

      attr_reader :dir, :config_dir

      def writable_target?(target)
        base = nearest_existing_parent(target)
        base && File.directory?(base) && File.writable?(base)
      end

      def nearest_existing_parent(path)
        current = File.exist?(path) ? path : File.dirname(path)
        current = File.dirname(current) until File.exist?(current) || current == File.dirname(current)
        current
      end

      def safe_slug
        cleaned = File.basename(dir).downcase.gsub(/[^a-z0-9._-]+/, "-").gsub(/\A[-.]+|[-.]+\z/, "")
        cleaned.empty? ? FALLBACK_SLUG : cleaned
      end
    end
  end
end
