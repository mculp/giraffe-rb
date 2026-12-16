# frozen_string_literal: true

require "open3"

module PrGraph
  module Contracts
    class SpecPaths
      # Each language's naming conventions for a test. A changed file named nothing like these owes no audit, so a
      # convention missing here is a spec nobody proves.
      SPEC_PATH = Regexp.union(
        %r{(\A|/)(spec|tests?)/(.+/)?[^/]+_spec\.rb\z}, %r{(\A|/)(spec|tests?)/(.+/)?(\w+_test|test_\w+)\.rb\z},
        /[._](spec|test|cy)\.[cm]?[jt]sx?\z/, %r{(\A|/)__tests__/.+\.[cm]?[jt]sx?\z},
        /_test\.(go|py|exs)\z/, %r{(\A|/)test_\w+\.py\z},
        /[a-z]Tests?\.(java|kt|php|swift)\z/, %r{(\A|/)[Tt]ests?/(.+/)?\w*Tests?\.(java|kt|php|swift)\z},
        %r{(\A|/)tests/[^/]+\.rs\z}
      )
      SOURCE_FILE = /\.(rb|rake|erb|haml|slim|jbuilder|rabl|builder|html|ejs|hbs|liquid|sh|[cm]?[jt]sx?|vue|svelte|py|go|rs|java|kt|swift|php|ex|exs|heex)\z/
      HIDDEN_PATH = %r{(\A|/)\.}
      # Code that exists to run tests rather than the product, beyond the specs themselves.
      TEST_CODE = %r{
        (\A|/)(spec|[Tt]ests?|__tests__)/ |
        (\A|/)(spec_helper|rails_helper|test_helper|conftest)\.\w+\z |
        (\A|/)config/environments/test\.rb\z |
        (\A|/)(jest|vitest|karma|mocha|cypress|playwright)\.config\.[cm]?[jt]s\z | \A[^/]+\.config\.[cm]?[jt]s\z
      }x
      EXECUTABLE_PATH = %r{\A(?:bin|exe)/(?:.+/)?[^/.]+\z}
      SHEBANG = /\A#!\s*(?:\/\S+\/env(?:\s+-\S+)*\s+|\/\S+\/)(?:ruby|sh|bash|python(?:\d+(?:\.\d+)*)?|node)(?:\s|\z)/

      def self.spec_path?(path)
        SPEC_PATH.match?(path)
      end

      # Whether a mutation here changes what the product does, rather than how it is tested or configured.
      def self.production_source?(path, root: nil)
        return false if HIDDEN_PATH.match?(path) || TEST_CODE.match?(path) || spec_path?(path)

        SOURCE_FILE.match?(path) || tracked_executable?(path, root: root)
      end

      def self.tracked_executable?(path, root: root)
        return false unless root && EXECUTABLE_PATH.match?(path)

        regular_file_in_root?(path, root: root) && tracked_file?(path, root: root) && recognized_shebang?(File.join(root, path))
      end

      def self.regular_file_in_root?(path, root: root)
        base = File.realpath(root)
        expanded = File.expand_path(path, base)
        File.lstat(expanded).file? && File.realpath(expanded).start_with?("#{base}/") && !path.split("/").include?("..")
      rescue Errno::ENOENT, Errno::ENOTDIR
        false
      end

      def self.tracked_file?(path, root: root)
        _, _, status = Open3.capture3("git", "-C", root, "ls-files", "--error-unmatch", "--", path)
        status.success?
      end

      def self.recognized_shebang?(full_path)
        first_line = File.open(full_path, "rb") { |file| file.gets("\n", 256) }.to_s.scrub
        SHEBANG.match?(first_line)
      end

      def self.changed_spec_paths(worktree, base_sha:, candidate:)
        return [] if base_sha == candidate

        validate_ancestor!(worktree, base_sha: base_sha, candidate: candidate)
        changed_paths(worktree, base_sha: base_sha, candidate: candidate).select { |path| spec_path?(path) }
      end

      def self.validate_ancestor!(worktree, base_sha:, candidate:)
        _, _, status = Open3.capture3("git", "-C", worktree, "merge-base", "--is-ancestor", base_sha, candidate)
        raise SpecAuditContract::SpecAuditError, "base #{base_sha} is not an ancestor of the candidate" unless status.success?
      end

      def self.changed_paths(worktree, base_sha:, candidate:)
        stdout, stderr, status = Open3.capture3("git", "-C", worktree, "diff", "--name-only", "--diff-filter=AMR", base_sha, candidate)
        raise SpecAuditContract::SpecAuditError, "git diff #{base_sha} #{candidate} failed: #{stderr.strip}" unless status.success?

        stdout.split("\n")
      end

      private_class_method :validate_ancestor!, :changed_paths
    end
  end
end
