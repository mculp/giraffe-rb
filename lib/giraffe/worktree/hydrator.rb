# frozen_string_literal: true

require "fileutils"
require "rbconfig"
require_relative "../command"
require_relative "../config/repo_location"
require_relative "setup_runner"

module Giraffe
  module Worktree
    # Safely hydrates strictly allowlisted, gitignored dependency directories into a fresh worktree
    # (CoW clone on macOS, symlink elsewhere) and runs configured setup_commands.
    class Hydrator
      ALLOWLIST = %w[node_modules .venv venv vendor/bundle].freeze

      # Hydrates only allowlisted gitignored dependency dirs in disposable proof checkouts (never runs setup_commands on candidate code).
      def self.for_proof(config:, command: Command.new)
        return unless config.fetch("worktree_hydrate", "auto") == "auto"
        ->(tree, git:) { new(config: config, git: git, worktree: tree, options: {command: command}).hydrate_dependencies }
      end

      def initialize(config:, git:, worktree:, options: {})
        @config, @git, @worktree = config, git, worktree
        @git_root = options.fetch(:git_root) { Config::RepoLocation.git_root(config) }
        @real_root = File.directory?(@git_root) ? File.realpath(@git_root) : @git_root
        @host_os = options.fetch(:host_os) { RbConfig::CONFIG["host_os"] }
        @command = options.fetch(:command) { Command.new }
      end

      def call
        hydrated = hydrate_dependencies
        ran = SetupRunner.new(config: config, workdir: workdir, worktree: worktree, options: {command: command}).call
        {"hydrated" => hydrated, "setup_commands" => ran}.reject { |_key, list| list.empty? }
      end

      def hydrate_dependencies
        auto_hydrate? ? candidate_paths.filter_map { |rel| hydrate_one(rel) } : []
      end

      private

      attr_reader :config, :git, :worktree, :git_root, :real_root, :host_os, :command

      def auto_hydrate? = config.fetch("worktree_hydrate", "auto") == "auto"
      def workdir = Config::RepoLocation.workdir(config, worktree: worktree)
      def darwin? = host_os.include?("darwin")

      def candidate_paths
        subdir = config["repo_subdir"]
        extra = subdir && !subdir.empty? ? ALLOWLIST.map { |dir| File.join(subdir, dir) } : []
        (ALLOWLIST + extra).uniq
      end

      def hydrate_one(rel)
        source = eligible_source(rel)
        return unless source
        target = File.join(worktree, rel)
        mode = link_or_clone(source: source, target: target)
        finalize_entry(rel: rel, target: target, mode: mode)
      end

      def eligible_source(rel)
        source, target = File.join(git_root, rel), File.join(worktree, rel)
        return unless File.directory?(source) && !File.exist?(target) && !File.symlink?(target)
        real_source = File.realpath(source)
        real_source if real_source.start_with?("#{real_root}/") && ignored_everywhere?(rel)
      end

      def ignored_everywhere?(rel)
        dir_rel = "#{rel}/"
        git.ignored?(git_root, path: dir_rel) && git.ignored?(worktree, path: dir_rel)
      end

      def link_or_clone(source:, target:)
        FileUtils.mkdir_p(File.dirname(target))
        return "clone" if darwin? && clone_directory?(source: source, target: target)
        File.symlink(source, target)
        "symlink"
      end

      def clone_directory?(source:, target:)
        result = command.capture(["cp", "-cR", source, target], cwd: worktree, timeout: config["check_timeout"])
        return true if result["status"].zero?
        FileUtils.rm_rf(target)
        false
      end

      def finalize_entry(rel:, target:, mode:)
        hide_symlink_if_needed(rel) if mode == "symlink" && dirty_path?(rel)
        return {"path" => rel, "mode" => mode} unless dirty_path?(rel)
        FileUtils.rm_rf(target)
        nil
      end

      def dirty_path?(rel)
        !git.call(worktree, "status", "--porcelain=v1", "--untracked-files=all", "--", rel).empty?
      end

      def hide_symlink_if_needed(rel)
        exclude = File.expand_path(git.call(worktree, "rev-parse", "--git-path", "info/exclude"), worktree)
        append_exclude(exclude, entry: "/#{rel}")
      end

      # Every worktree of a repository shares this file, so looking and adding are one step.
      def append_exclude(exclude, entry:)
        FileUtils.mkdir_p(File.dirname(exclude))
        File.open(exclude, "a+") do |file|
          file.flock(File::LOCK_EX)
          file.puts(entry) unless file.each_line(chomp: true).include?(entry)
        end
      end
    end
  end
end
