# frozen_string_literal: true

require_relative "backends"
require_relative "branch_name"
require_relative "config/discovery"
require_relative "config/extends_loader"
require_relative "config/file_parser"
require_relative "config/profile_loader"
require_relative "config/repo_defaults"
require_relative "config/repo_location"
require_relative "config/validator"
require_relative "errors"
require_relative "workflows/library"

module Giraffe
  class Config
    DEFAULTS = {
      "store" => "local", "branch_prefix" => "giraffe/", "backend" => Backends::DEFAULT, "base" => "origin/main", "pr_base" => "main", "pr_draft" => true, "spec_command" => [], "checks" => [], "lint" => [], "build_commands" => [], "setup_commands" => [], "worktree_hydrate" => "auto", "check_env" => {}, "screen_checks" => [], "screen_check_paths" => [], "ignored_checks" => [], "check_timeout" => 600,
      "sandbox_checks" => true, "runner" => "claude", "claude_bin" => "claude", "model" => "sonnet", "models" => {},
      "max_turns" => 30, "call_budget_usd" => 3.0, "run_budget_usd" => 25.0, "call_timeout" => 900,
      "max_run_seconds" => 7200, "max_model_calls" => 60, "max_build_attempts" => 5,
      "max_fix_rounds" => 3, "instructions" => [], "skills" => {}, "dry_run" => false,
      "max_active_milestones" => 2, "max_active_issues" => 2, "per_milestone_cap" => nil,
      # BUILD's shell: sandbox mode ("standard", "strict", or "off"), roles that get it, extra writable paths, and allowed hosts.
      "build_sandbox" => "standard",
      "shell_roles" => ["build"], "shell_writes" => ["~/.bundle", "~/.gem"],
      "shell_domains" => ["rubygems.org", "*.rubygems.org", "github.com", "*.github.com", "*.githubusercontent.com", "registry.npmjs.org", "*.npmjs.org"]
    }.freeze
    attr_reader :data, :workflow_dirs

    def self.discover(start_dir = Dir.pwd) = Discovery.find(start_dir)
    def self.parse(path) = FileParser.parse(path)

    def self.load(path, overrides: {})
      return build({}, root: Dir.pwd, overrides: overrides) unless path
      loaded = ExtendsLoader.load(path)
      build(loaded.data, root: loaded.root, overrides: overrides).with_workflow_dirs(loaded.workflow_dirs)
    end

    def self.build(raw, root:, overrides:)
      merged = raw.merge(overrides)
      new(DEFAULTS.merge(RepoDefaults.apply(merged, root: root)), relative_to: root, omitted: %w[checks spec_command] - merged.keys)
    end
    private_class_method :build

    def initialize(data, relative_to: Dir.pwd, resolved: false, omitted: [])
      @data, @resolved, @workflow_dirs = data.dup, resolved, [].freeze
      resolve_paths!(relative_to) unless resolved
      Validator.validate!(data: @data, resolved: resolved, omitted: omitted)
      @data["branch_prefix"] = BranchName.normalize_prefix(@data["branch_prefix"])
    end

    def [](key) = data[key]
    def fetch(key, *default, &block) = data.fetch(key, *default, &block)

    def pinned(plan = nil)
      return self if data.key?("workflow_snapshot")
      plan ||= Workflows::Library.new(self).resolve
      # The editor's "preview" describes a draft; it is never part of what a run pins.
      self.class.new(data.merge("workflow_snapshot" => plan.except("preview")), resolved: true).with_workflow_dirs(workflow_dirs)
    end

    # Directories of file-backed workflows, ordered so that later ones override earlier ones.
    def with_workflow_dirs(dirs) = dup.tap { |copy| copy.workflow_dirs = dirs.dup.freeze }

    protected

    attr_writer :workflow_dirs

    private

    def resolve_paths!(root)
      resolve_directories!(root)
      resolve_database!(root) if data["backend"] == "sqlite"
      data["script"] = File.expand_path(data["script"], root) if data["script"]
      data["profiles"] = ProfileLoader.load(data: data, root: root)
    end

    def resolve_directories!(root)
      in_dotdir = File.basename(root) == ".giraffe"
      data["repo"] = File.expand_path(data.fetch("repo", in_dotdir ? ".." : "."), root)
      loc = RepoLocation.resolve(data["repo"])
      data["git_root"], data["repo_subdir"] = loc.git_root, loc.repo_subdir
      data["runs_dir"] = File.expand_path(data.fetch("runs_dir", in_dotdir ? "runs" : ".giraffe/runs"), root)
    end

    def resolve_database!(root)
      default = File.join(data["runs_dir"], "giraffe.sqlite3")
      data["database"] = File.expand_path(data.fetch("database", default), root)
    end
  end
end
