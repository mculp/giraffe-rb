# frozen_string_literal: true

require "fileutils"
require "rbconfig"
require "tmpdir"
require_relative "verdict"

module Giraffe
  module Eval
    # Runs pinned base_sha tests against a disposable copy of the candidate, and candidate-authored tests separately.
    class BaseTestRunner
      def initialize(checks) = @checks = checks

      def clean?(directory, task:, scope:, source:)
        pinned_ok?(directory, task: task, source: source) && candidate_ok?(directory, task: task, scope: scope)
      end

      private

      attr_reader :checks

      def pinned_ok?(directory, task:, source:)
        return run_paths?(directory, task: task, paths: existing(directory, paths: task.grade_tests)) unless source
        paths = task.grade_tests.select { |path| source.file?(path, sha: task.base_sha) }
        return true if paths.empty?
        with_base_copy(directory, paths: paths, source: source, sha: task.base_sha) { |copy| run_paths?(copy, task: task, paths: paths) }
      end

      def candidate_ok?(directory, task:, scope:)
        changed = scope[:changed_files].select { |path| path.match?(%r{\Atests/.+_test\.rb\z}) && File.file?(File.join(directory, path)) }
        run_paths?(directory, task: task, paths: (changed + scope[:new_test_files]).uniq)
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

      def existing(directory, paths:) = paths.select { |path| File.file?(File.join(directory, path)) }
    end
  end
end
