# frozen_string_literal: true

require "set"

module Giraffe
  module Sandbox
    # Resolves read-only git metadata directories for a linked worktree (or submodule) whose .git is a gitfile.
    # Returns canonical paths outside the checkout only, refusing missing, cyclic, non-git, or credential-overlapping dirs.
    class GitWorktreePaths
      MAX_BYTES = 4096
      MAX_DEPTH = 4

      def initialize(checkout, home:, credentials:)
        @checkout, @home, @credentials = checkout, home, credentials
      end

      def call
        return [] unless File.directory?(checkout)
        real_checkout = real_dir(checkout)
        return [] unless real_checkout
        resolve_from(real_checkout)
      end

      private

      attr_reader :checkout, :home, :credentials

      def resolve_from(real_checkout)
        dot_git = File.join(real_checkout, ".git")
        gitdir = real_gitdir_from_file(dot_git, base: real_checkout)
        return [] unless gitdir && valid_gitdir?(gitdir, dot_git: dot_git)
        collect_chain(gitdir).reject { |dir| inside?(dir, parent: real_checkout) }.uniq
      end

      def real_gitdir_from_file(dot_git, base:)
        raw = read_regular_file(dot_git)
        return nil unless raw
        target = parse_gitdir(raw)
        target && real_dir(File.expand_path(target, base))
      end

      def parse_gitdir(raw)
        line = raw.lines.first&.chomp
        return nil unless line&.start_with?("gitdir:")
        value = line.delete_prefix("gitdir:").sub(/\A[ \t]+/, "")
        value unless value.empty? || value.include?("\0")
      end

      def collect_chain(start)
        dirs, visited, current = [], Set.new, start
        MAX_DEPTH.times { current = step_chain(dirs, visited: visited, current: current) }
        dirs
      end

      def step_chain(dirs, visited:, current:)
        return nil if current.nil? || visited.include?(current) || !safe_dir?(current) || !git_metadata_dir?(current)
        visited << current
        dirs << current
        next_commondir(current)
      end

      def next_commondir(dir)
        value = read_single_line(File.join(dir, "commondir"))
        value && real_dir(File.expand_path(value, dir))
      end

      def valid_gitdir?(dir, dot_git:)
        safe_dir?(dir) && git_metadata_dir?(dir) && matching_backlink?(dir, dot_git: dot_git)
      end

      def matching_backlink?(dir, dot_git:)
        backlink = File.join(dir, "gitdir")
        return true unless regular_file?(backlink)
        backlink_target(backlink, base: dir) == dot_git
      end

      def backlink_target(path, base:)
        raw = read_single_line(path)
        raw && File.realpath(File.expand_path(raw, base))
      rescue SystemCallError
        nil
      end

      def read_single_line(path)
        value = read_regular_file(path)&.lines&.first&.chomp
        value unless value.nil? || value.empty? || value.include?("\0")
      end

      def git_metadata_dir?(dir)
        regular_file?(File.join(dir, "HEAD")) &&
          (regular_file?(File.join(dir, "commondir")) || bare_git_layout?(dir))
      end

      def bare_git_layout?(dir)
        File.directory?(File.join(dir, "objects")) && File.directory?(File.join(dir, "refs"))
      end

      def safe_dir?(dir)
        return false if dir == "/" || dir == home || inside?(home, parent: dir)
        credentials.none? { |rel| overlap?(dir, store: File.join(home, rel)) }
      end

      def overlap?(path, store:) = path == store || inside?(path, parent: store) || inside?(store, parent: path)
      def inside?(path, parent:) = path == parent || path.start_with?("#{parent}/")

      def regular_file?(path)
        File.lstat(path).file?
      rescue SystemCallError
        false
      end

      def real_dir(path)
        resolved = File.realpath(path)
        resolved if File.directory?(resolved)
      rescue SystemCallError
        nil
      end

      def read_regular_file(path)
        return nil unless bounded_regular_file?(path)
        raw = File.binread(path, MAX_BYTES)&.force_encoding(Encoding::UTF_8)
        raw if raw&.valid_encoding?
      rescue SystemCallError
        nil
      end

      def bounded_regular_file?(path)
        stat = File.lstat(path)
        stat.file? && stat.size.positive? && stat.size <= MAX_BYTES
      end
    end
  end
end
