# frozen_string_literal: true

module Giraffe
  module Sandbox
    # Discovers writable gem/bundler paths and readable Ruby version-manager runtimes for a target worktree.
    class RubyPaths
      ENV_PATHS = %w[GEM_HOME BUNDLE_PATH BUNDLE_USER_HOME BUNDLE_USER_CACHE BUNDLE_USER_CONFIG BUNDLE_USER_PLUGIN].freeze
      HOMEBREW_GEMS = %w[/opt/homebrew/lib/ruby/gems /usr/local/lib/ruby/gems].freeze

      def initialize(cwd:, env: ENV, home: Dir.home)
        @cwd, @env, @home = cwd, env, home
      end

      def writable
        [*explicit_writes, Gem.dir, Gem.bindir, *manager_writes, *rvm_dirs("gems"), *existing_dirs(HOMEBREW_GEMS), *bundler_cache].uniq
      end

      def readable
        [*ruby_installs, *manager_reads, *rvm_dirs("rubies")].uniq
      end

      private

      attr_reader :cwd, :env, :home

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
        roots = [*mise_roots.map { |r| File.join(r, "installs", "ruby") }, *rbenv_roots.map { |r| File.join(r, "versions") },
                 *asdf_roots.map { |r| File.join(r, "installs", "ruby") }, File.join(home, ".rubies")]
        roots.uniq.flat_map { |base| select_versions(base, version: version) }
      end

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

      def target_version
        raw = read_ruby_version || read_tool_versions || read_mise_toml
        raw&.delete_prefix("ruby-")
      end

      def read_ruby_version
        path = File.join(cwd, ".ruby-version")
        present(File.read(path, encoding: Encoding::UTF_8).lines.first&.strip) if File.file?(path)
      end

      def read_tool_versions
        path = File.join(cwd, ".tool-versions")
        return nil unless File.file?(path)
        File.read(path, encoding: Encoding::UTF_8)[/^\s*ruby\s+([^\s#]+)/, 1]
      end

      def read_mise_toml
        path = %w[mise.toml .mise.toml].map { |name| File.join(cwd, name) }.find { |file| File.file?(file) }
        return nil unless path
        File.read(path, encoding: Encoding::UTF_8)[/^\s*ruby\s*=\s*["']([^"']+)["']/, 1]
      end

      def manager_roots = existing_dirs([*mise_roots, *rbenv_roots, *asdf_roots])
      def mise_roots = [present(env["MISE_DATA_DIR"]), xdg_path(key: "XDG_DATA_HOME", fallback: ".local/share", leaf: "mise")].compact.uniq
      def rbenv_roots = [present(env["RBENV_ROOT"]), File.join(home, ".rbenv")].compact.uniq
      def asdf_roots = [present(env["ASDF_DATA_DIR"]), present(env["ASDF_DIR"]), File.join(home, ".asdf")].compact.uniq
      def rvm_dirs(subdir) = [present(env["rvm_path"]), File.join(home, ".rvm")].compact.uniq.flat_map { |root| child_dirs(File.join(root, subdir)) }
      def bundler_cache = existing_dirs([xdg_path(key: "XDG_CACHE_HOME", fallback: ".cache", leaf: "bundle")])
      def xdg_path(key:, fallback:, leaf:) = File.join(present(env[key]) || File.join(home, fallback), leaf)
      def child_dirs(base) = File.directory?(base) ? Dir.children(base).sort.map { |name| File.join(base, name) }.select { |dir| File.directory?(dir) } : []
      def existing_dirs(paths) = paths.uniq.select { |dir| File.directory?(dir) }
      def present(value) = value && !value.strip.empty? ? value.strip : nil
    end
  end
end
