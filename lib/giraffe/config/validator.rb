# frozen_string_literal: true

require_relative "../../../scripts/pr_ci_contract"
require_relative "../../../scripts/temper_cli"
require_relative "../backends"
require_relative "../errors"
require_relative "../post_publication_config"
require_relative "../workflows/settings"
require_relative "branch_prefix"
require_relative "check_commands"
require_relative "client_parity"
require_relative "repo_location"
require_relative "run_limits"
require_relative "shell_settings"

module Giraffe
  class Config
    # Validates configuration keys, repository/backend references, command shapes, and numeric bounds.
    class Validator
      EXTRA_KEYS = %w[repo git_root repo_subdir runs_dir context database github_repo script profiles unsandboxed_checks checkout_hooks].freeze
      POSITIVE_NUMBERS = %w[check_timeout call_timeout call_budget_usd run_budget_usd].freeze
      POSITIVE_INTS = %w[max_turns max_fix_rounds].freeze
      PROJECT_LIMITS = %w[max_active_milestones max_active_issues per_milestone_cap].freeze
      BOOLEANS = %w[dry_run sandbox_checks pr_draft].freeze

      def self.validate!(data:, resolved:, omitted: []) = new(data: data, resolved: resolved, omitted: omitted).validate!
      def self.allowed_keys = Config::DEFAULTS.keys + EXTRA_KEYS + PostPublicationConfig::KEYS + Workflows::Settings::KEYS + ClientParity::KEYS

      def initialize(data:, resolved:, omitted: [])
        @data, @resolved, @omitted = data, resolved, Array(omitted)
      end

      def validate!
        validate_keys!
        validate_storage!
        validate_commands!
        validate_limits!
      end

      private

      attr_reader :data, :resolved, :omitted

      def validate_keys!
        unknown = data.keys - allowed_keys
        unknown.delete("workflow_snapshot") if resolved
        raise Error, "unknown configuration key(s): #{unknown.join(', ')}" if unknown.any?
        validate_policies!
      end

      def validate_policies!
        raise Error, "checkout_hooks must be refuse" if data.key?("checkout_hooks") && data["checkout_hooks"] != "refuse"
        RepoLocation.validate!(data)
        Workflows::Settings.validate!(data)
        PostPublicationConfig.validate!(data)
        ClientParity.validate!(data)
      end

      def allowed_keys = self.class.allowed_keys

      def validate_storage!
        backend = data.fetch("backend", Backends::DEFAULT)
        raise Error, "backend must be #{Backends.names.join(' or ')}, not #{backend}" unless Backends.names.include?(backend)
        raise Error, "repo does not exist" unless File.directory?(data.fetch("repo"))
        validate_backend_keys!(backend)
        raise Error, "store must be local or mirrored" unless %w[local mirrored].include?(data["store"])
      end

      def validate_backend_keys!(backend) = backend == "sqlite" ? validate_sqlite_keys! : validate_temper_keys!(backend)

      def validate_sqlite_keys!
        raise Error, "context is not read by the sqlite backend" if data.key?("context")
        raise Error, "database must be a file path" unless nonempty_string?(data["database"])
      end

      def validate_temper_keys!(backend)
        raise Error, "database is not read by the #{backend} backend" if data.key?("database")
        raise Error, "context is required (Temper context ref)" if mirrored_without_context?
      end

      def mirrored_without_context?
        data["store"] == "mirrored" && !data["context"].to_s.match?(PrGraph::TemperCli::CONTEXT_REF)
      end

      def validate_commands!
        validate_refs!
        BranchPrefix.validate!(data)
        CheckCommands.validate!(data)
        validate_spec_command!(data["spec_command"]) unless resolved || (omitted.include?("spec_command") && data["spec_command"] == [])
        raise Error, "at least one executable check is required" if data["checks"].empty? && !omitted.include?("checks")
      end

      def validate_refs!
        raise Error, "model must be a non-empty string" unless nonempty_string?(data["model"])
        raise Error, "models must map role names to model names" unless valid_models?(data["models"])
        raise Error, "github_repo must be OWNER/NAME" unless data["github_repo"].nil? || data["github_repo"].to_s.match?(PrGraph::PrCiContract::REPOSITORY_NAME)
        raise Error, "base must be a Git ref" unless valid_git_ref?(data["base"])
        raise Error, "pr_base must be a ref name" unless valid_pr_base?(data["pr_base"])
      end

      def validate_limits!
        validate_positive_numbers!
        validate_project_limits!
        ShellSettings.validate!(data)
        raise Error, "runner must be claude or scripted" unless %w[claude scripted].include?(data["runner"])
        BOOLEANS.each { |key| raise Error, "#{key} must be boolean" unless [true, false].include?(data[key]) }
      end

      def validate_positive_numbers!
        POSITIVE_NUMBERS.each { |key| raise Error, "#{key} must be positive" unless positive_number?(data[key]) }
        POSITIVE_INTS.each { |key| raise Error, "#{key} must be a positive integer" unless positive_int?(data[key]) }
        RunLimits.validate!(data)
      end

      def validate_project_limits!
        PROJECT_LIMITS.each do |key|
          next if valid_project_limit?(key)
          suffix = key == "per_milestone_cap" ? " or null" : ""
          raise Error, "#{key} must be a positive integer#{suffix}"
        end
      end

      def valid_project_limit?(key)
        value = data[key]
        (value.nil? && (key == "per_milestone_cap" || !data.key?(key))) || positive_int?(value)
      end

      def validate_spec_command!(command)
        raise Error, "spec_command must be an argument array naming {spec}" unless valid_spec_array?(command)
        raise Error, "spec_command must pass the line as --flag={line}, which a whole-file run can drop" if separate_line_flag?(command)
      end

      def valid_spec_array?(command) = command.is_a?(Array) && command.all?(String) && command.any? { |arg| arg.include?("{spec}") }
      def separate_line_flag?(command) = command.each_cons(2).any? { |flag, value| flag.start_with?("-") && value == "{line}" }
      def valid_models?(models) = models.is_a?(Hash) && models.all? { |key, value| key.is_a?(String) && nonempty_string?(value) }
      def valid_git_ref?(ref) = !ref.to_s.empty? && !ref.to_s.start_with?("-") && !ref.to_s.match?(/[\r\n]/)
      def valid_pr_base?(ref) = nonempty_string?(ref) && !ref.start_with?("-")
      def nonempty_string?(value) = value.is_a?(String) && !value.empty?
      def positive_number?(value) = value.is_a?(Numeric) && value.positive? && value.finite?
      def positive_int?(value) = value.is_a?(Integer) && value.positive?
    end
  end
end
