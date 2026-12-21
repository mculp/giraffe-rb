# frozen_string_literal: true

require "fileutils"
require "rbconfig"
require_relative "../../config/repo_location"

module Giraffe
  module Steps
    class Reproduce
      # Models write a probe outside the repository. Its bytes are persisted so resuming does not require the
      # old process or a session transcript, and it runs in a disposable checkout so it cannot touch the worktree.
      class Probe
        def initialize(git:, checks:, directory:, subdir: nil)
          @git, @checks, @directory, @subdir = git, checks, directory, subdir
        end

        # Which interpreter a probe needs, chosen from the checked-out workdir: Node only for a package.json
        # with no Gemfile or gemspec beside it.
        Stack = Struct.new(:file, :program, :label)
        RUBY = Stack.new("probe.rb", RbConfig.ruby, "ruby stored-probe.rb").freeze
        NODE = Stack.new("probe.mjs", "node", "node stored-probe.mjs").freeze

        def self.for_dir(dir)
          node = File.file?(File.join(dir, "package.json")) && Dir.glob(File.join(dir, "{Gemfile,*.gemspec}")).empty?
          node ? NODE : RUBY
        end

        # Runs the source in a disposable checkout of `sha`, taken from `repo`, and returns the check's result: its command,
        # exit code and excerpt, with "command" set to the stored probe's label.
        def run(source, repo:, sha:)
          git.at_commit(repo, sha: sha) { |tree| execute(workdir: Config::RepoLocation.workdir_for(tree, subdir: subdir), source: source) }
        end

        private

        attr_reader :git, :checks, :directory, :subdir

        def execute(workdir:, source:)
          stack = self.class.for_dir(workdir)
          result = checks.run(workdir, commands: [[stack.program, store(file: stack.file, source: source)]]).first
          result.merge("command" => stack.label)
        end

        def store(file:, source:)
          FileUtils.mkdir_p(directory, mode: 0o700)
          File.join(directory, file).tap { |path| File.write(path, source, mode: "w", perm: 0o600) }
        end
      end
    end
  end
end
