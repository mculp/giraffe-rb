# frozen_string_literal: true

require_relative "target_ruby"

module Giraffe
  module Sandbox
    # Discovers writable gem/bundler paths and readable Ruby version-manager runtimes for a target worktree.
    class RubyPaths
      ENV_PATHS = %w[GEM_HOME BUNDLE_PATH BUNDLE_USER_HOME BUNDLE_USER_CACHE BUNDLE_USER_CONFIG BUNDLE_USER_PLUGIN].freeze
      HOMEBREW_GEMS = %w[/opt/homebrew/lib/ruby/gems /usr/local/lib/ruby/gems].freeze

      def initialize(cwd:, env: ENV, home: Dir.home)
        @cwd, @env, @home = cwd, env, home
        @target_ruby = TargetRuby.new(cwd: cwd, env: env, home: home)
      end

      def writable
        [*explicit_writes, Gem.dir, Gem.bindir, *manager_writes, *rvm_dirs("gems"), *existing_dirs(HOMEBREW_GEMS), *bundler_cache].uniq
      end

      def readable
        [*ruby_installs, *existing_dirs([*install_roots, *rvm_parents]), *manager_reads, *rvm_dirs("rubies")].uniq
      end

      def target_bin_dir = target_ruby.bin_dir
      def env_with_target_path(base_env) = target_ruby.env_with_path(base_env)

      private

      attr_reader :cwd, :env, :home, :target_ruby

      def explicit_writes
        single = ENV_PATHS.filter_map { |key| present(env[key]) }
        gem_paths = env["GEM_PATH"].to_s.split(File::PATH_SEPARATOR).reject(&:empty?)
        [*single, *gem_paths, bundle_config_path].compact
      end

      def bundle_config_path
        path = File.join(cwd, ".bundle", "config")
        return nil unless File.file?(path)
        value = File.read(path, encoding: Encoding::UTF_8)[/^\s*BUNDLE_PATH:\s*["']?([^"'\r\n]+?)["']?\s*$/, 1]
        present(value)
      end

      def manager_writes
        installs = ruby_installs.flat_map { |dir| [File.join(dir, "lib", "ruby", "gems"), File.join(dir, "bin")] }
        shims = manager_roots.map { |root| File.join(root, "shims") }.select { |dir| File.directory?(dir) }
        [*installs, *shims]
      end

      def manager_reads
        manager_roots.flat_map { |root| %w[shims libexec version].map { |name| File.join(root, name) } }.select { |path| File.exist?(path) }
      end

      def ruby_installs
        version = target_version
        install_roots.uniq.flat_map { |base| select_versions(base, version: version) }
      end

      def install_roots
        [*mise_roots.map { |r| File.join(r, "installs", "ruby") }, *rbenv_roots.map { |r| File.join(r, "versions") },
         *asdf_roots.map { |r| File.join(r, "installs", "ruby") }, File.join(home, ".rubies")]
      end

      def rvm_parents = [present(env["rvm_path"]), File.join(home, ".rvm")].compact.map { |root| File.join(root, "rubies") }

      def select_versions(base, version:)
        dirs = child_dirs(base)
        return dirs if dirs.empty? || version.nil?
        matched = dirs.select { |dir| version_matches?(File.basename(dir), version: version) }
        matched.empty? ? dirs : matched
      end

      def version_matches?(name, version:)
        clean = name.delete_prefix("ruby-")
        clean == version || clean.start_with?("#{version}.")
      end

      def target_version = target_ruby.version

      def manager_roots = existing_dirs([*mise_roots, *rbenv_roots, *asdf_roots])
      def mise_roots = [present(env["MISE_DATA_DIR"]), xdg_path(key: "XDG_DATA_HOME", fallback: ".local/share", leaf: "mise")].compact.uniq
      def rbenv_roots = [present(env["RBENV_ROOT"]), File.join(home, ".rbenv")].compact.uniq
      def asdf_roots = [present(env["ASDF_DATA_DIR"]), present(env["ASDF_DIR"]), File.join(home, ".asdf")].compact.uniq
      def rvm_dirs(subdir) = [present(env["rvm_path"]), File.join(home, ".rvm")].compact.uniq.flat_map { |root| child_dirs(File.join(root, subdir)) }
      def bundler_cache = existing_dirs([xdg_path(key: "XDG_CACHE_HOME", fallback: ".cache", leaf: "bundle")])
      def xdg_path(key:, fallback:, leaf:) = File.join(present(env[key]) || File.join(home, fallback), leaf)
      def child_dirs(base) = File.directory?(base) ? listed_dirs(base) : []

      def listed_dirs(base)
        Dir.children(base).sort.map { |name| File.join(base, name) }.select { |dir| File.directory?(dir) }
      rescue Errno::EACCES, Errno::EPERM
        []
      end

      def existing_dirs(paths) = paths.uniq.select { |dir| File.directory?(dir) }
      def present(value) = value && !value.strip.empty? ? value.strip : nil
    end
  end
end
