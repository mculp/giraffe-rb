# frozen_string_literal: true

require_relative "../config"
require_relative "../runners/claude_argv"
require_relative "../runners/task"
require_relative "presets"
require_relative "vanilla_argv"

module Giraffe
  module Eval
    # One side of the comparison: a preset name, or a JSON/YAML file of Giraffe or vanilla overrides.
    Arm = Data.define(:name, :overrides) do
      # What the bench sets for every trial. An arm that set one could publish, outspend its budget or grade itself.
      const_set(:FIXED, %w[repo git_root repo_subdir runs_dir base pr_base store backend database context github_repo
                           run_budget_usd call_budget_usd max_run_seconds checks lint verify_checks spec_command workflow_snapshot
                           screen_checks screen_check_paths workflow_checks workflow_tools ignored_checks unsandboxed_checks
                           check_env check_timeout setup_commands].freeze)

      def self.resolve(choice)
        return new(name: choice, overrides: Presets::NAMED[choice]) if Presets::NAMED.key?(choice)
        raise Error, "unknown arm #{choice.inspect}: use #{Presets::NAMED.keys.join(', ')} or a config file" unless File.file?(choice.to_s)
        new(name: File.basename(choice, ".*"), overrides: Config.parse(choice)).checked
      end

      def vanilla? = overrides["mode"] == "vanilla"
      def mode = vanilla? ? "vanilla" : "giraffe"

      def checked
        fixed = overrides.keys & self.class::FIXED
        raise Error, "arm #{name} may not set #{fixed.join(', ')}" if fixed.any?
        self
      end

      # The trial's config. Every Giraffe arm stops where the trial says, whatever its workflow says. That is after VERIFY
      # unless the trial has a pull request of its own to finish, so no trial publishes by accident.
      def settings(trial)
        return overrides.merge(trial) if vanilla?
        overrides.merge(trial).merge("workflow" => workflow(trial.fetch("workflow", {})))
      end

      # Raises for a config, workflow, runner or model name that a live trial would refuse.
      def validate!(trial, enforce_budget: false)
        return validate_vanilla!(trial, enforce_budget: enforce_budget) if vanilla?
        config = Config.new(Config::DEFAULTS.merge(settings(trial)))
        config.pinned
        check_models!(config) if config["runner"] == "claude"
      end

      private

      # A trial can skip steps too. The arm's own skips stay, and a step that the arm removed is not there to skip.
      def workflow(trial)
        own = overrides.fetch("workflow", {})
        settled = own["removed"].to_a + own["skips"].to_a.map { |skip| skip["node"] }
        skips = own["skips"].to_a + trial["skips"].to_a.reject { |skip| settled.include?(skip["node"]) }
        merged = own.merge("finish" => "VERIFY").merge(trial, "skips" => skips)
        skips.empty? ? merged.except("skips") : merged
      end

      def validate_vanilla!(trial, enforce_budget: false)
        merged = settings(trial)
        VanillaArgv.new(merged, prompt: "", budget_usd: merged.fetch("run_budget_usd", 1.0), cwd: merged.fetch("repo", "."))
                   .validate!(enforce_budget: enforce_budget)
      end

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
