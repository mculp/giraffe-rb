# frozen_string_literal: true

module Giraffe
  module Sandbox
    # Bounded, symlink-safe file and realpath helpers for inspecting git metadata without following unsafe pointers.
    module SafeGitFiles
      MAX_BYTES = 4096

      def real_target(path, base:, prefix: nil, file_ok: false)
        value = read_line(path, prefix: prefix)
        return nil unless value
        resolve_path(File.expand_path(value, base), file_ok: file_ok)
      end

      def resolve_path(path, file_ok: false)
        file_ok ? File.realpath(path) : real_dir(path)
      rescue SystemCallError
        nil
      end

      def read_line(path, prefix: nil)
        line = read_regular_file(path)&.lines&.first&.chomp
        value = prefix ? strip_prefix(line, prefix: prefix) : line
        value unless value.nil? || value.empty? || value.include?("\0")
      end

      def strip_prefix(line, prefix:) = line&.start_with?(prefix) ? line.delete_prefix(prefix).sub(/\A[ \t]+/, "") : nil

      def regular_file?(path)
        File.lstat(path).file?
      rescue SystemCallError
        false
      end

      def bounded_regular_file?(path)
        stat = File.lstat(path)
        stat.file? && stat.size.positive? && stat.size <= MAX_BYTES
      rescue SystemCallError
        false
      end

      def read_regular_file(path)
        return nil unless bounded_regular_file?(path)
        raw = File.binread(path, MAX_BYTES)&.force_encoding(Encoding::UTF_8)
        raw if raw&.valid_encoding?
      rescue SystemCallError
        nil
      end

      def real_dir(path)
        resolved = File.realpath(path)
        resolved if File.directory?(resolved)
      rescue SystemCallError
        nil
      end
    end

    # Resolves read-only git metadata for a linked worktree whose root .git is a gitfile (walking up for monorepo subdirs).
    # Requires a matching <gitdir>/gitdir backlink and <commondir>/worktrees/<name> containment so tampered or forged
    # pointers cannot expose unrelated repositories, credentials, or parent working-tree files.
    class GitWorktreePaths
      include SafeGitFiles

      MAX_ASCENT = 16
      Metadata = Data.define(:git_dirs, :read_literals, :dot_git)
      EMPTY = Metadata.new(git_dirs: [], read_literals: [], dot_git: nil)

      def initialize(checkout, home:, credentials:)
        @checkout, @home, @credentials = checkout, home, credentials
      end

      def call = metadata.git_dirs

      def metadata
        real_checkout = real_dir(checkout)
        return EMPTY unless real_checkout
        dot_git, parents = find_gitfile(real_checkout)
        dot_git ? build_metadata(dot_git: dot_git, parents: parents, checkout: real_checkout) : EMPTY
      end

      private

      attr_reader :checkout, :home, :credentials

      def find_gitfile(current, parents: [], depth: MAX_ASCENT)
        return [nil, []] if depth.zero? || current.nil?
        result = inspect_level(current, parents: parents)
        return result if result
        next_dir, next_parents = step_parent(current, parents: parents)
        find_gitfile(next_dir, parents: next_parents, depth: depth - 1)
      end

      def inspect_level(current, parents:)
        return [nil, []] if boundary?(current)
        dot_git = File.join(current, ".git")
        return [dot_git, parents] if bounded_regular_file?(dot_git)
        [nil, []] if File.exist?(dot_git) || File.symlink?(dot_git)
      end

      def step_parent(current, parents:)
        parent = File.dirname(current)
        return nil if parent == current || boundary?(parent)
        [parent, [*parents, parent]]
      end

      def build_metadata(dot_git:, parents:, checkout:)
        dirs = verified_worktree_dirs(dot_git)
        return EMPTY if dirs.empty?
        external = dirs.reject { |dir| inside?(dir, parent: checkout) }.uniq
        Metadata.new(git_dirs: external, read_literals: read_literals(parents, dot_git: dot_git), dot_git: dot_git)
      end

      def read_literals(parents, dot_git:)
        return [] if parents.empty?
        ignores = parents.map { |dir| File.join(dir, ".gitignore") }.select { |path| regular_file?(path) }
        [*parents, dot_git, *ignores]
      end

      def verified_worktree_dirs(dot_git)
        gitdir = real_target(dot_git, base: File.dirname(dot_git), prefix: "gitdir:")
        return [] unless gitdir && valid_worktree_gitdir?(gitdir, dot_git: dot_git)
        commondir = verified_commondir(gitdir)
        commondir ? [gitdir, commondir] : []
      end

      def valid_worktree_gitdir?(dir, dot_git:)
        safe_dir?(dir) && regular_file?(File.join(dir, "HEAD")) && matching_backlink?(dir, dot_git: dot_git)
      end

      def verified_commondir(gitdir)
        commondir = real_target(File.join(gitdir, "commondir"), base: gitdir)
        return nil unless commondir && safe_dir?(commondir) && bare_git_layout?(commondir)
        commondir if contained_worktree?(gitdir, commondir: commondir)
      end

      def contained_worktree?(gitdir, commondir:)
        worktrees_dir = File.dirname(gitdir)
        File.basename(worktrees_dir) == "worktrees" && File.dirname(worktrees_dir) == commondir
      end

      def matching_backlink?(dir, dot_git:)
        backlink = File.join(dir, "gitdir")
        regular_file?(backlink) && real_target(backlink, base: dir, file_ok: true) == dot_git
      end

      def bare_git_layout?(dir)
        regular_file?(File.join(dir, "HEAD")) && File.directory?(File.join(dir, "objects")) && File.directory?(File.join(dir, "refs"))
      end

      def boundary?(dir) = dir == "/" || dir == home || inside?(home, parent: dir)
      def safe_dir?(dir) = !boundary?(dir) && credentials.none? { |rel| overlap?(dir, store: File.join(home, rel)) }
      def overlap?(path, store:) = path == store || inside?(path, parent: store) || inside?(store, parent: path)
      def inside?(path, parent:) = path == parent || path.start_with?("#{parent}/")
    end
  end
end
