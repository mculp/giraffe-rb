# frozen_string_literal: true

require_relative "../config"
require_relative "../config/extends_loader"
require_relative "../config/repo_location"
require_relative "check"
require_relative "path_checks"
require_relative "profile_checks"
require_relative "workflow_checks"

module Giraffe
  class Doctor
    # Validates configuration syntax/schema, repository and runs_dir paths, profile files, and file-backed workflows.
    class ConfigChecks
      State = Data.define(:config_data, :root, :repo)

      def initialize(config_path: nil, config: nil, cwd: Dir.pwd)
        @config_path, @config, @cwd = config_path, config, cwd
      end

      def call
        return from_loaded_config if config
        resolved = config_path || Config.discover(cwd)
        resolved ? from_config_file(resolved) : no_config_result
      end

      private

      attr_reader :config_path, :config, :cwd

      def from_loaded_config
        data = config.data
        state = State.new(config_data: data, root: data["repo"], repo: data["repo"])
        checks = [Check.pass("config", summary: "Configuration is valid"), PathChecks.repo(data["repo"]),
                  PathChecks.runs_dir(data["runs_dir"]), ProfileChecks.for_loaded(data), WorkflowChecks.call(config)]
        [checks, state]
      end

      def no_config_result
        detail = "No configuration was found from #{cwd} up to its Git root. Pass --config FILE to validate repository settings, paths, instructions, skills, and checks."
        checks = [Check.warn("config", summary: "No config file specified", detail: detail, fix: "Run bin/giraffe doctor --config FILE"),
                  PathChecks.repo(cwd, blocking: false)]
        [checks, State.new(config_data: nil, root: cwd, repo: cwd)]
      end

      def from_config_file(path)
        full = File.expand_path(path)
        return missing_file_result(full) unless File.file?(full)
        evaluate(Config::ExtendsLoader.load(full, validate_keys: false), full: full)
      rescue Error => error
        parse_error_result(full, error: error)
      end

      def parse_error_result(full, error:)
        check = Check.fail("config", summary: "Config file could not be parsed", detail: error.message, fix: "Fix the syntax or extends entries of #{full}")
        [[check], State.new(config_data: nil, root: File.dirname(full), repo: cwd)]
      end

      def missing_file_result(full)
        check = Check.fail("config", summary: "Config file not found", detail: full, fix: "Create or pass an existing --config FILE")
        [[check], State.new(config_data: nil, root: File.dirname(full), repo: cwd)]
      end

      def evaluate(loaded, full:)
        data = resolved_data(loaded.data, root: loaded.root)
        checks = file_checks(data, loaded: loaded, full: full)
        [checks, State.new(config_data: data, root: loaded.root, repo: data["repo"])]
      end

      def file_checks(data, loaded:, full:)
        omitted = %w[checks spec_command] - loaded.data.keys
        validity = validate_check(data, full: full, omitted: omitted)
        checks = [validity, PathChecks.repo(data["repo"]), PathChecks.runs_dir(data["runs_dir"]), ProfileChecks.new(data: data, root: loaded.root).call]
        return checks unless validity["status"] == "pass"
        checks << WorkflowChecks.call(Config.new(data, resolved: true, omitted: omitted).with_workflow_dirs(loaded.workflow_dirs))
      end

      def resolved_data(raw, root:)
        data = Config::DEFAULTS.merge(Config::RepoDefaults.apply(raw, root: root))
        resolve_paths!(data, root: root)
        data["database"] = File.expand_path(data.fetch("database", File.join(data["runs_dir"], "giraffe.sqlite3")), root) if data["backend"] == "sqlite"
        data
      end

      def resolve_paths!(data, root:)
        in_dotdir = File.basename(root) == ".giraffe"
        data["repo"] = File.expand_path(data.fetch("repo", in_dotdir ? ".." : "."), root)
        loc = Config::RepoLocation.resolve(data["repo"])
        data["git_root"], data["repo_subdir"] = loc.git_root, loc.repo_subdir
        data["runs_dir"] = File.expand_path(data.fetch("runs_dir", in_dotdir ? "runs" : ".giraffe/runs"), root)
      end

      def validate_check(data, full:, omitted: [])
        Config::Validator.validate!(data: data, resolved: false, omitted: omitted)
        Check.pass("config", summary: "Configuration is valid", detail: full)
      rescue Error, Workflows::Invalid => error
        Check.fail("config", summary: "Configuration validation failed", detail: error.message, fix: "Fix invalid keys or values in #{full}")
      end
    end
  end
end
