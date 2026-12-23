# frozen_string_literal: true

require "fileutils"
require_relative "../../command"
require_relative "../../config/repo_location"
require_relative "../../errors"
require_relative "probe_stack"

module Giraffe
  module Steps
    class Reproduce
      # Models write a probe outside the repository. Its bytes are persisted so resuming does not require the
      # old process or a session transcript, and it runs in a disposable checkout so it cannot touch the worktree.
      class Probe
        def initialize(git:, checks:, directory:, config: {})
          @git, @checks, @directory, @config = git, checks, directory, config
        end

        # Runs the source in a disposable checkout of `sha`, taken from `repo`, and returns the check's result: its command,
        # exit code and excerpt, with "command" set to the stored probe's label.
        def run(source, repo:, sha:)
          git.at_commit(repo, sha: sha) { |tree| execute(tree, source: source) }
        end

        private

        attr_reader :git, :checks, :directory, :config

        # A monorepo keeps its environment in the package or at the root of the checkout.
        def execute(tree, source:)
          workdir = Config::RepoLocation.workdir(config, worktree: tree)
          stack = ProbeStack.resolve(workdir, config: config)
          program, path = stack.program_in(workdir, tree), store(file: stack.file, source: source)
          check_syntax!(workdir, stack: stack, command: [program, *stack.syntax_check, path])
          checks.run(workdir, commands: [[program, path]]).first.merge("command" => stack.label)
        end

        # A syntax error exits nonzero and quotes the source, so it could pass for the reported defect.
        def check_syntax!(workdir, stack:, command:)
          result = checks.run(workdir, commands: [command]).first
          return if result["exit_code"].zero?
          raise InvalidOutput, "the probe must be #{stack.language} source, because the harness runs it as `#{stack.label}`; " \
                               "its syntax check failed: #{Command.tail(result['excerpt'])}"
        end

        def store(file:, source:)
          FileUtils.mkdir_p(directory, mode: 0o700)
          File.join(directory, file).tap { |path| File.write(path, source, mode: "w", perm: 0o600) }
        end
      end
    end
  end
end
