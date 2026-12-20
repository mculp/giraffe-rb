# frozen_string_literal: true

require "tmpdir"

module Giraffe
  module Sandbox
    # Default user cache and config locations under one temporary directory, so Bundler, RuboCop and XDG tools never
    # read or write the home folder. BUNDLE_APP_CONFIG is left alone so a repo's own .bundle/config still applies.
    class CacheEnv
      def cache
        File.join(File.realpath(Dir.tmpdir), "giraffe-cache")
      end

      def defaults
        {"XDG_CACHE_HOME" => cache, "RUBOCOP_CACHE_ROOT" => File.join(cache, "rubocop")}.merge(bundler)
      end

      private

      def bundler
        home = File.join(cache, "bundle")
        {"BUNDLE_USER_HOME" => home, "BUNDLE_USER_CONFIG" => File.join(home, "config"),
         "BUNDLE_USER_CACHE" => File.join(home, "cache"), "BUNDLE_USER_PLUGIN" => File.join(home, "plugin")}
      end
    end
  end
end
