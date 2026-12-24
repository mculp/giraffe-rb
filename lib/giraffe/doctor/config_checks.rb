# frozen_string_literal: true

require "open3"
require_relative "../config"
require_relative "../config/extends_loader"
require_relative "../config/repo_location"
require_relative "check"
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
        checks = [Check.pass("config", summary: "Configuration is valid"), repo_check(data["repo"]),
                  runs_dir_check(data["runs_dir"]), ProfileChecks.for_loaded(data), WorkflowChecks.call(config)]
        [checks, state]
      end

      def no_config_result
        detail = "Pass --config FILE to validate repository settings, paths, instructions, skills, and checks."
        checks = [Check.warn("config", summary: "No config file specified", detail: detail, fix: "Run bin/giraffe doctor --config FILE"),
                  repo_check(cwd, blocking: false)]
        [checks, State.new(config_data: nil, root: cwd, repo: cwd)]
      end

      def from_config_file(path)
        full = File.expand_path(path)
        return missing_file_result(full) unless File.file?(full)
        Config::ExtendsLoader.load(full, validate_keys: false).then { |loaded| evaluate_raw(loaded.data, full: full, workflow_dirs: loaded.workflow_dirs) }
      rescue Error => error
        parse_error_result(full, error: error)
      end

      def parse_error_result(full, error:)
        check = Check.fail("config", summary: "Config file could not be parsed", detail: error.message, fix: "Fix JSON or YAML syntax in #{full}")
        [[check], State.new(config_data: nil, root: File.dirname(full), repo: cwd)]
      end

      def missing_file_result(full)
        check = Check.fail("config", summary: "Config file not found", detail: full, fix: "Create or pass an existing --config FILE")
        [[check], State.new(config_data: nil, root: File.dirname(full), repo: cwd)]
      end

      def evaluate_raw(raw, full:, workflow_dirs: [])
        root = File.dirname(full)
        data = resolved_data(raw, root: root)
        checks = raw_checks(data, full: full, omitted: %w[checks spec_command] - raw.keys, workflow_dirs: workflow_dirs)
        [checks, State.new(config_data: data, root: root, repo: data["repo"])]
      end

      def raw_checks(data, full:, omitted:, workflow_dirs:)
        root = File.dirname(full)
        cfg_check = validate_check(data, full: full, omitted: omitted)
        checks = [cfg_check, repo_check(data["repo"]), runs_dir_check(data["runs_dir"]), ProfileChecks.new(data: data, root: root).call]
        return checks unless cfg_check["status"] == "pass"
        checks + [WorkflowChecks.call(Config.new(data, relative_to: root, resolved: true, workflow_dirs: workflow_dirs))]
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

      def repo_check(path, blocking: true)
        loc = Config::RepoLocation.resolve(path)
        return Check.pass("repo", summary: "Git repository is ready", detail: repo_detail(loc)) if File.directory?(path) && git_repo?(loc.git_root)
        detail = File.directory?(path) ? "#{path} is not a Git repository" : "#{path} does not exist"
        fix = "Set repo in config to an existing Git checkout"
        blocking ? Check.fail("repo", summary: "Repository path is not a valid Git repo", detail: detail, fix: fix) : Check.warn("repo", summary: "Current directory is not a Git repo", detail: detail, fix: fix)
      end

      def repo_detail(loc)
        loc.monorepo? ? "#{loc.repo} (git root: #{loc.git_root}, subdir: #{loc.repo_subdir})" : loc.repo
      end

      def git_repo?(path)
        return false unless File.directory?(path)
        File.exist?(File.join(path, ".git")) || git_rev_parse?(path)
      end

      def git_rev_parse?(path)
        Open3.capture3("git", "-C", path, "rev-parse", "--git-dir").last.success?
      rescue SystemCallError
        false
      end

      def runs_dir_check(path)
        return writable_dir_check(path) if File.exist?(path)
        parent = nearest_existing_parent(path)
        return Check.pass("runs_dir", summary: "runs_dir parent is writable", detail: "#{path} (parent: #{parent})") if parent && File.writable?(parent)
        Check.fail("runs_dir", summary: "runs_dir cannot be created", detail: "#{path} has no writable parent directory", fix: "Choose a writable runs_dir path")
      end

      def writable_dir_check(path)
        return Check.pass("runs_dir", summary: "runs_dir exists and is writable", detail: path) if File.directory?(path) && File.writable?(path)
        Check.fail("runs_dir", summary: "runs_dir is not a writable directory", detail: path, fix: "Ensure #{path} is a writable directory")
      end

      def nearest_existing_parent(path)
        current = File.dirname(path)
        current = File.dirname(current) until File.exist?(current) || current == File.dirname(current)
        File.directory?(current) ? current : nil
      end
    end
  end
end
