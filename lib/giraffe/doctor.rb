# frozen_string_literal: true

require "json"
require "rbconfig"
require_relative "doctor/advisory_checks"
require_relative "doctor/config_checks"
require_relative "doctor/environment_checks"

module Giraffe
  # Read-only setup diagnostics for CLI and Control consumers. Makes zero network or model calls.
  class Doctor
    LABELS = {"pass" => "PASS", "warn" => "WARN", "fail" => "FAIL"}.freeze

    def self.run_cli(options, out: $stdout, cwd: Dir.pwd)
      report = new(config_path: options[:config], cwd: cwd).call
      out.puts(options[:json] ? JSON.pretty_generate(report) : format(report))
      exit(report["ok"] ? 0 : 1)
    end

    def self.format(report)
      lines = report.fetch("checks").map { |check| format_check(check) }
      status = report["ok"] ? "OK" : "FAILED"
      (lines + ["", "Doctor: #{status} (#{counts(report.fetch('checks'))})"]).join("\n")
    end

    def self.format_check(check)
      head = "[#{LABELS.fetch(check['status'], check['status'].upcase)}] #{check['id']}: #{check['summary']}"
      extra = [check["detail"] && "  detail: #{check['detail']}", check["fix"] && "  fix: #{check['fix']}"].compact
      [head, *extra].join("\n")
    end

    def self.counts(checks)
      %w[pass warn fail].map { |kind| "#{checks.count { |c| c['status'] == kind }} #{kind}" }.join(", ")
    end

    private_class_method :format_check, :counts

    def initialize(config_path: nil, config: nil, cwd: Dir.pwd, **env_options)
      @config_path, @config, @cwd, @env_options = config_path, config, cwd, env_options
    end

    def call
      cfg_checks, state = ConfigChecks.new(config_path: config_path, config: config, cwd: cwd).call
      env_checks = EnvironmentChecks.new(state: state, options: env_options).call
      checks = cfg_checks + env_checks + advisories(state.config_data, config_checks: cfg_checks)
      {"ok" => checks.none? { |check| check["status"] == "fail" }, "checks" => checks}
    end

    private

    attr_reader :config_path, :config, :cwd, :env_options

    # Only a valid configuration has the shapes the advisories read.
    def advisories(data, config_checks:)
      return [] if data.nil? || config_checks.any? { |check| check["status"] == "fail" }
      AdvisoryChecks.new(data, home: env_options.fetch(:home, Dir.home)).call
    end
  end
end
