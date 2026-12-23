# frozen_string_literal: true

require "fileutils"
require "rbconfig"
require "tmpdir"
require_relative "verdict"

module Giraffe
  module Eval
    # Says whether a candidate left the repository's tests green. That is not whether it solved the ticket: Grader
    # decides that with solution_sha's tests, and nothing here reads those as a verdict.
    #
    # A test the solution left alone still holds, so its base_sha version runs over whatever the candidate did to it. A
    # test the solution rewrote asserts what the ticket changes, so the candidate's own version runs, never base_sha's.
    class BaseTestRunner
      def initialize(checks) = @checks = checks

      def clean?(directory, task:, scope:, source:)
        pinned, own = existing_tests(directory, task: task, source: source).partition { |path| kept_by_solution?(path, task: task, source: source) }
        pinned_ok?(directory, task: task, paths: pinned, source: source) && own_ok?(directory, task: task, own: own, scope: scope)
      end

      private

      attr_reader :checks

      # The grade tests the repository had before the ticket. Without a source, the ones the candidate has must do.
      def existing_tests(directory, task:, source:)
        task.grade_tests.select { |path| source ? source.file?(path, sha: task.base_sha) : File.file?(File.join(directory, path)) }
      end

      def kept_by_solution?(path, task:, source:)
        source && source.file(path, sha: task.base_sha) == source.file(path, sha: task.solution_sha)
      end

      def pinned_ok?(directory, task:, paths:, source:)
        return true if paths.empty?
        with_base_copy(directory, paths: paths, source: source, sha: task.base_sha) { |copy| run_paths?(copy, task: task, paths: paths) }
      end

      # Deleting a test is no way to pass it.
      def own_ok?(directory, task:, own:, scope:)
        return false unless own.all? { |path| File.file?(File.join(directory, path)) }
        changed = scope[:changed_files].select { |path| path.match?(%r{\Atests/.+_test\.rb\z}) && File.file?(File.join(directory, path)) }
        run_paths?(directory, task: task, paths: own | changed | scope[:new_test_files])
      end

      def with_base_copy(directory, paths:, source:, sha:)
        Dir.mktmpdir("giraffe-eval-base-tests-") do |copy|
          copy_tree(directory, to: copy)
          paths.each { |path| write_safe(copy, rel: path, content: source.file(path, sha: sha)) }
          yield copy
        end
      end

      def copy_tree(from, to:)
        Dir.children(from).reject { |name| name == ".git" }.each { |name| FileUtils.cp_r(File.join(from, name), File.join(to, name)) }
      end

      def write_safe(root, rel:, content:)
        clear_symlinks!(root, rel: rel)
        target = File.join(root, rel)
        FileUtils.mkdir_p(File.dirname(target))
        FileUtils.rm_f(target)
        File.binwrite(target, content)
      end

      def clear_symlinks!(root, rel:)
        cursor = root
        rel.split("/").each do |part|
          cursor = File.join(cursor, part)
          FileUtils.rm_rf(cursor) if File.symlink?(cursor)
        end
      end

      def run_paths?(directory, task:, paths:)
        return true if paths.empty?
        Verdict.of(checks.run(directory, commands: paths.map { |path| task.test_argv(path, ruby: RbConfig.ruby) })) == "passed"
      end
    end
  end
end
