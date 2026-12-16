# frozen_string_literal: true

require_relative "../runners/tool_profile"
require_relative "seatbelt"

module Giraffe
  module Sandbox
    # The shell config["shell_roles"] get: any command, in Claude Code's sandbox. It writes in its worktree,
    # config["shell_writes"] and the running Ruby's gems, reaches only config["shell_domains"], and reads of the home
    # directory only what a check that reaches the network may read. A credential store stays unreadable even where
    # it sits on PATH, because a path the sandbox is told to read opens it whatever else denies it.
    class ClaudeShell
      def initialize(config) = @config = config

      def profile(cwd)
        writes = [*config["shell_writes"], Gem.dir].uniq
        Runners::ToolProfile.sandboxed(writes: writes, domains: config["shell_domains"], hidden: ["~/", *credentials],
                                       readable: [*Seatbelt.new.readable_with_the_network(File.realpath(cwd)), *writes].reject { |path| credential?(path) })
      end

      private

      attr_reader :config

      def credentials = Seatbelt::CREDENTIALS.map { |path| File.join(File.realpath(Dir.home), path) }
      def credential?(path) = credentials.any? { |store| path == store || path.start_with?("#{store}/") }
    end
  end
end
