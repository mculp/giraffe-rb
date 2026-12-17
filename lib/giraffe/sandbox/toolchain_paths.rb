# frozen_string_literal: true

require_relative "ruby_paths"

module Giraffe
  module Sandbox
    # Discovers target-repo Ruby and Node package caches and version-manager runtimes for BUILD's standard sandbox.
    class ToolchainPaths
      NODE_ENV_CACHES = %w[NPM_CONFIG_CACHE npm_config_cache PNPM_STORE_DIR PNPM_HOME YARN_CACHE_FOLDER COREPACK_HOME].freeze
      NODE_CACHES = %w[.npm Library/pnpm/store .local/share/pnpm/store .pnpm-store Library/Caches/Yarn .cache/yarn .yarn .cache/node/corepack].freeze

      def initialize(cwd:, env: ENV, home: Dir.home)
        @cwd, @env, @home = cwd, env, home
        @ruby = RubyPaths.new(cwd: cwd, env: env, home: home)
      end

      def writable = normalize([*ruby.writable, *node_writable])
      def readable = normalize([*ruby.readable, *node_readable])

      private

      attr_reader :cwd, :env, :home, :ruby

      def node_writable
        explicit = NODE_ENV_CACHES.filter_map { |key| present(env[key]) }
        caches = NODE_CACHES.map { |rel| File.join(home, rel) }.select { |dir| File.directory?(dir) }
        npm_default = File.file?(File.join(cwd, "package.json")) ? [File.join(home, ".npm")] : []
        [*explicit, *caches, *npm_default]
      end

      def node_readable
        candidates = [*nvm_dirs, *nodenv_dirs, *volta_dirs, *fnm_dirs, *mise_node_dirs, *asdf_node_dirs]
        candidates.uniq.select { |dir| File.directory?(dir) }
      end

      def nvm_dirs = [File.join(present(env["NVM_DIR"]) || File.join(home, ".nvm"), "versions", "node")]
      def nodenv_dirs = [present(env["NODENV_ROOT"]) || File.join(home, ".nodenv")].flat_map { |root| %w[versions shims].map { |name| File.join(root, name) } }
      def volta_dirs = [present(env["VOLTA_HOME"]) || File.join(home, ".volta")]
      def fnm_dirs = [File.join(home, ".fnm"), File.join(home, "Library", "Application Support", "fnm")]
      def mise_node_dirs = [File.join(present(env["MISE_DATA_DIR"]) || File.join(home, ".local", "share", "mise"), "installs", "node")]
      def asdf_node_dirs = [File.join(present(env["ASDF_DATA_DIR"]) || present(env["ASDF_DIR"]) || File.join(home, ".asdf"), "installs", "nodejs")]

      def normalize(paths) = paths.map { |path| canonical(path) }.uniq

      def canonical(path)
        expanded = File.expand_path(path, cwd)
        return File.realpath(expanded) if File.exist?(expanded)
        existing = deepest_existing(expanded)
        existing ? expanded.sub(existing, File.realpath(existing)) : expanded
      end

      def deepest_existing(path)
        current = File.dirname(path)
        current = File.dirname(current) until File.exist?(current) || current == File.dirname(current)
        File.exist?(current) ? current : nil
      end

      def present(value) = value && !value.strip.empty? ? value.strip : nil
    end
  end
end
