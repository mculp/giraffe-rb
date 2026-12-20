# frozen_string_literal: true

require_relative "../command"
require_relative "../errors"
require_relative "../sandbox/ruby_paths"

module Giraffe
  module Worktree
    # Executes configured setup_commands sequentially inside a newly created worktree with
    # git credentials disabled, target-repo Ruby/Node PATH priority, and check_timeout enforcement.
    class SetupRunner
      NO_GIT_CREDENTIALS = {
        "GIT_TERMINAL_PROMPT" => "0",
        "GIT_CONFIG_COUNT" => "1",
        "GIT_CONFIG_KEY_0" => "credential.helper",
        "GIT_CONFIG_VALUE_0" => ""
      }.freeze

      def initialize(config:, workdir:, worktree:, options: {})
        @config, @workdir, @worktree = config, workdir, worktree
        @command = options.fetch(:command) { Command.new }
        @env = options.fetch(:env, ENV)
      end

      def call
        commands = Array(config["setup_commands"])
        return [] if commands.empty?
        run_env = setup_env
        commands.map { |argv| run_one(argv, run_env: run_env) }
      end

      private

      attr_reader :config, :workdir, :worktree, :command, :env

      def run_one(argv, run_env:)
        result = command.capture(argv, cwd: workdir, env: run_env, clean_env: true, timeout: config["check_timeout"])
        raise Error, failure_message(argv, result: result) unless result["status"].zero?
        {"command" => argv, "label" => label_for(argv), "exit_code" => 0}
      end

      def failure_message(argv, result:)
        output = Command.tail("#{result['stdout']}#{result['stderr']}")
        "worktree setup_command failed (#{result['status']}): #{argv.join(' ')}: #{output}"
      end

      def setup_env
        base = env.slice(*Command::PROJECT_ENV).merge(config.fetch("check_env", {})).merge("CI" => "1").merge(NO_GIT_CREDENTIALS)
        with_ruby = Sandbox::RubyPaths.new(cwd: workdir, env: env).env_with_target_path(base)
        prepend_node_bins(with_ruby)
      end

      def prepend_node_bins(target_env)
        bins = node_bin_dirs
        return target_env if bins.empty?
        existing = target_env["PATH"].to_s.split(File::PATH_SEPARATOR).reject(&:empty?)
        target_env.merge("PATH" => (bins + existing).uniq.join(File::PATH_SEPARATOR))
      end

      def node_bin_dirs
        [workdir, worktree].uniq.map { |dir| File.join(dir, "node_modules", ".bin") }.select { |dir| File.directory?(dir) }
      end

      def label_for(argv)
        Array(argv).first(3).filter_map { |token| safe_token(token.to_s) }.join(" ")
      end

      def safe_token(token)
        clean = token.include?("/") || token.include?("\\") ? File.basename(token) : token
        clean unless clean.empty?
      end
    end
  end
end
