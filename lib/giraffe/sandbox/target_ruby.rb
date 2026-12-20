# frozen_string_literal: true

require "rubygems/version"

module Giraffe
  module Sandbox
    # Resolves a target worktree's declared Ruby version (.ruby-version, .tool-versions, mise.toml) to its installed bin/.
    class TargetRuby
      def initialize(cwd:, env: ENV, home: Dir.home)
        @cwd, @env, @home = cwd, env, home
      end

      def version
        raw = read_ruby_version || read_tool_versions || read_mise_toml
        raw&.delete_prefix("ruby-")
      end

      def bin_dir
        target = version
        return nil unless target
        dir = pick_install(matching_installs(target), target: target)
        dir && File.join(dir, "bin")
      end

      def env_with_path(base_env)
        bindir = bin_dir
        return base_env unless bindir
        base_env.merge("PATH" => prepend_path(base_env["PATH"], bindir: bindir))
      end

      private

      attr_reader :cwd, :env, :home

      def matching_installs(target)
        install_bases.flat_map { |base| child_dirs(base) }.select { |dir| runnable_match?(dir, target: target) }
      end

      def runnable_match?(dir, target:)
        version_matches?(File.basename(dir), target: target) && File.file?(File.join(dir, "bin", "ruby"))
      end

      def pick_install(dirs, target:)
        return nil if dirs.empty?
        exact = dirs.find { |dir| clean_version(dir) == target }
        exact || dirs.max_by { |dir| sort_key(clean_version(dir)) }
      end

      def sort_key(text) = [Gem::Version.correct?(text) ? 1 : 0, Gem::Version.correct?(text) ? Gem::Version.new(text) : text]
      def clean_version(dir) = File.basename(dir).delete_prefix("ruby-")
      def version_matches?(name, target:) = name.delete_prefix("ruby-").then { |clean| clean == target || clean.start_with?("#{target}.") }

      def install_bases
        [*mise_bases, *rbenv_bases, *asdf_bases, File.join(home, ".rubies"), "/opt/rubies", *rvm_bases].uniq
      end

      def mise_bases = [present(env["MISE_DATA_DIR"]), xdg_path("XDG_DATA_HOME", fallback: ".local/share", leaf: "mise")].compact.map { |r| File.join(r, "installs", "ruby") }
      def rbenv_bases = [present(env["RBENV_ROOT"]), File.join(home, ".rbenv")].compact.map { |r| File.join(r, "versions") }
      def asdf_bases = [present(env["ASDF_DATA_DIR"]), present(env["ASDF_DIR"]), File.join(home, ".asdf")].compact.map { |r| File.join(r, "installs", "ruby") }
      def rvm_bases = [present(env["rvm_path"]), File.join(home, ".rvm")].compact.map { |r| File.join(r, "rubies") }

      def prepend_path(current, bindir:)
        parts = current.to_s.split(File::PATH_SEPARATOR).reject { |item| item.empty? || item == bindir }
        [bindir, *parts].join(File::PATH_SEPARATOR)
      end

      def read_ruby_version
        path = File.join(cwd, ".ruby-version")
        present(File.read(path, encoding: Encoding::UTF_8).lines.first&.strip) if File.file?(path)
      end

      def read_tool_versions
        path = File.join(cwd, ".tool-versions")
        File.read(path, encoding: Encoding::UTF_8)[/^\s*ruby\s+([^\s#]+)/, 1] if File.file?(path)
      end

      def read_mise_toml
        path = %w[mise.toml .mise.toml].map { |name| File.join(cwd, name) }.find { |file| File.file?(file) }
        File.read(path, encoding: Encoding::UTF_8)[/^\s*ruby\s*=\s*["']([^"']+)["']/, 1] if path
      end

      def xdg_path(key, fallback:, leaf:) = File.join(present(env[key]) || File.join(home, fallback), leaf)
      def child_dirs(base) = File.directory?(base) ? listed_dirs(base) : []

      def listed_dirs(base)
        Dir.children(base).sort.map { |name| File.join(base, name) }.select { |dir| File.directory?(dir) }
      rescue Errno::EACCES, Errno::EPERM
        []
      end

      def present(value) = value && !value.strip.empty? ? value.strip : nil
    end
  end
end
