# frozen_string_literal: true

require_relative "../config"
require_relative "../runners/claude_argv"
require_relative "../runners/task"
require_relative "presets"

module Giraffe
  module Eval
    # One side of the comparison: a preset's name, or a JSON or YAML file of config overrides.
    Arm = Data.define(:name, :overrides) do
      # What the bench sets for every trial. An arm that set one could publish, outspend its budget or grade itself.
      const_set(:FIXED, %w[repo git_root repo_subdir runs_dir base pr_base store backend database context github_repo
                           run_budget_usd call_budget_usd max_run_seconds checks lint verify_checks spec_command workflow_snapshot
                           screen_checks screen_check_paths workflow_checks workflow_tools ignored_checks unsandboxed_checks
                           check_env check_timeout setup_commands].freeze)

      def self.resolve(choice)
        return new(name: choice, overrides: Presets::ALL[choice]) if Presets::ALL.key?(choice)
        raise Error, "unknown arm #{choice.inspect}: use #{Presets::ALL.keys.join(', ')} or a config file" unless File.file?(choice.to_s)
        new(name: File.basename(choice, ".*"), overrides: Config.parse(choice)).checked
      end

      def checked
        fixed = overrides.keys & self.class::FIXED
        raise Error, "arm #{name} may not set #{fixed.join(', ')}" if fixed.any?
        self
      end

      # The trial's config. Every arm stops after VERIFY, whatever its workflow says, so no trial publishes.
      def settings(trial)
        workflow = overrides.fetch("workflow", {}).merge("finish" => "VERIFY")
        overrides.merge(trial).merge("workflow" => workflow)
      end

      # Raises for a config, workflow or model name that a live trial would refuse.
      def validate!(trial)
        config = Config.new(Config::DEFAULTS.merge(settings(trial)))
        config.pinned
        check_models!(config) if config["runner"] == "claude"
      end

      private

      def check_models!(config)
        [config["model"], *config["models"].values].each { |model| check_model!(config, model: model) }
      end

      def check_model!(config, model:)
        task = Runners::Task.new(step: "build", prompt: "", schema: {}, cwd: ".", budget_usd: 1, model: model)
        Runners::ClaudeArgv.new(config: config, task: task)
      end
    end
  end
end
