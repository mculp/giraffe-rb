# frozen_string_literal: true

require "json"
require_relative "backends"
require_relative "config/profile_loader"
require_relative "config/validator"
require_relative "errors"
require_relative "workflows/library"

module Giraffe
  class Config
    DEFAULTS = {
      "store" => "mirrored", "backend" => Backends::DEFAULT, "base" => "origin/main", "pr_base" => "main", "spec_command" => [], "checks" => [], "lint" => [], "screen_checks" => [], "check_timeout" => 600,
      "sandbox_checks" => true, "runner" => "claude", "claude_bin" => "claude", "model" => "sonnet", "models" => {},
      "max_turns" => 30, "call_budget_usd" => 3.0, "run_budget_usd" => 25.0, "call_timeout" => 900,
      "max_fix_rounds" => 3, "instructions" => [], "skills" => {}, "dry_run" => false,
      "max_active_milestones" => 2, "max_active_issues" => 2, "per_milestone_cap" => nil,
      # BUILD's shell: sandbox mode ("standard", "strict", or "off"), roles that get it, extra writable paths, and allowed hosts.
      "build_sandbox" => "standard",
      "shell_roles" => ["build"], "shell_writes" => ["~/.bundle", "~/.gem"],
      "shell_domains" => ["rubygems.org", "*.rubygems.org", "github.com", "*.github.com", "*.githubusercontent.com", "registry.npmjs.org", "*.npmjs.org"]
    }.freeze
    attr_reader :data

    def self.load(path, overrides: {})
      raw = path ? JSON.parse(File.read(path, encoding: Encoding::UTF_8)) : {}
      root = path ? File.dirname(File.expand_path(path)) : Dir.pwd
      new(DEFAULTS.merge(raw).merge(overrides), relative_to: root)
    rescue JSON::ParserError => e
      raise Error, "invalid configuration JSON: #{e.message}"
    end

    def initialize(data, relative_to: Dir.pwd, resolved: false)
      @data = data.dup
      @resolved = resolved
      resolve_paths!(relative_to) unless resolved
      Validator.validate!(data: @data, resolved: resolved)
    end

    def [](key) = data[key]
    def fetch(key, *default, &block) = data.fetch(key, *default, &block)

    def pinned(plan = nil)
      return self if data.key?("workflow_snapshot")
      plan ||= Workflows::Library.new(self).resolve
      # The editor's "preview" describes a draft; it is never part of what a run pins.
      self.class.new(data.merge("workflow_snapshot" => plan.except("preview")), resolved: true)
    end

    private

    def resolve_paths!(root)
      resolve_directories!(root)
      resolve_database!(root) if data["backend"] == "sqlite"
      data["script"] = File.expand_path(data["script"], root) if data["script"]
      data["profiles"] = ProfileLoader.load(data: data, root: root)
    end

    def resolve_directories!(root)
      data["repo"] = File.expand_path(data.fetch("repo", "."), root)
      data["runs_dir"] = File.expand_path(data.fetch("runs_dir", ".giraffe/runs"), root)
    end

    def resolve_database!(root)
      default = File.join(data["runs_dir"], "giraffe.sqlite3")
      data["database"] = File.expand_path(data.fetch("database", default), root)
    end
  end
end
