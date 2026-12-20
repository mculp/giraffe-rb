# frozen_string_literal: true

require_relative "../runners/tool_profile"
require_relative "cache_env"
require_relative "seatbelt"
require_relative "toolchain_paths"

module Giraffe
  module Sandbox
    # The shell config["shell_roles"] get during BUILD. Mode "standard" (default) runs inside Claude Code's sandbox with
    # auto-detected Ruby/Node package caches and version managers; "strict" limits writes to config["shell_writes"] and
    # Gem.dir; "off" runs unsandboxed while leaving credential scrubbing and Git::WriterState enforcement intact.
    class ClaudeShell
      def initialize(config, env: ENV, home: Dir.home)
        @config, @env, @home = config, env, home
      end

      def profile(cwd)
        mode = config.fetch("build_sandbox", "standard")
        return Runners::ToolProfile.unsandboxed if mode == "off"
        sandboxed_profile(cwd: File.realpath(cwd), mode: mode)
      end

      private

      attr_reader :config, :env, :home

      def sandboxed_profile(cwd:, mode:)
        detected = mode == "standard" ? ToolchainPaths.new(cwd: cwd, env: env, home: real_home) : nil
        writes = allowed_writes(cwd: cwd, detected: detected)
        reads = allowed_reads(cwd: cwd, writes: writes, detected: detected)
        Runners::ToolProfile.sandboxed(writes: writes, domains: config["shell_domains"], hidden: ["~/", *credentials], readable: reads)
      end

      def allowed_writes(cwd:, detected:)
        explicit = Array(config["shell_writes"]).map { |path| normalize_explicit(path, cwd: cwd) }
        extra = detected ? detected.writable.reject { |path| overlaps_credential?(path, cwd: cwd) } : []
        [*explicit, Gem.dir, CacheEnv.new.cache, *extra].uniq
      end

      def allowed_reads(cwd:, writes:, detected:)
        base = Seatbelt.new.readable_with_the_network(cwd)
        extra = detected ? detected.readable : []
        root = monorepo_root(cwd)
        [*base, *writes, *extra, root].compact.reject { |path| overlaps_credential?(path, cwd: cwd) }.uniq
      end

      def monorepo_root(cwd)
        subdir = config["repo_subdir"]
        return if subdir.nil? || subdir.empty?
        suffix = "/#{subdir}"
        cwd.delete_suffix(suffix) if cwd.end_with?(suffix)
      end

      def normalize_explicit(path, cwd:)
        return path if path.start_with?("~/", "/")
        File.expand_path(path, cwd)
      end

      def real_home = File.directory?(home) ? File.realpath(home) : File.expand_path(home)
      def credentials = Seatbelt::CREDENTIALS.map { |path| File.join(real_home, path) }

      # Blocks exact credential paths, anything inside them, and any ancestor (such as /, ~, ~/.config, ~/.local/share).
      def overlaps_credential?(path, cwd:)
        resolved = resolve_for_check(path, cwd: cwd)
        resolved == "/" || credentials.any? { |store| overlap?(resolved, store: store) }
      end

      def overlap?(path, store:) = path == store || path.start_with?("#{store}/") || store.start_with?("#{path}/")

      def resolve_for_check(path, cwd:)
        expanded = path.start_with?("~/") ? File.join(real_home, path.delete_prefix("~/")) : File.expand_path(path, cwd)
        File.exist?(expanded) ? File.realpath(expanded) : expanded
      end
    end
  end
end
