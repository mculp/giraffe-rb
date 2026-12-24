# frozen_string_literal: true

require "fileutils"
require "json"
require_relative "config"
require_relative "doctor"
require_relative "errors"
require_relative "init/formatter"
require_relative "init/gitignore_warning"
require_relative "init/orca_runs_dir"
require_relative "init/stack_detector"
require_relative "init/yaml_renderer"

module Giraffe
  # Inspects a local git repository and generates a minimal, runnable .giraffe/config.yml.
  class Init
    DEFAULT_CONFIG = File.join(".giraffe", "config.yml")

    def self.run_cli(options, out: $stdout)
      init = new(dir: options.fetch(:dir) { Dir.pwd }, output: options[:output])
      result = options[:write] ? init.write(force: options[:force] == true) : init.preview
      out.puts(options[:json] ? JSON.pretty_generate(result) : Formatter.format(result))
      exit 0
    end

    def initialize(dir: Dir.pwd, output: nil, env: ENV)
      @dir = File.expand_path(dir)
      @output = output
      @env = env
    end

    def preview
      ensure_directory!
      detected = detect
      yaml = YamlRenderer.render(detected)
      {"ok" => true, "dir" => dir, "config_path" => config_path, "exists" => File.exist?(config_path), "detected" => detected,
       "yaml" => yaml, "doctor_preview" => preview_doctor(yaml), "warnings" => warnings(detected)}
    end

    def write(force: false)
      ensure_writable!(force: force)
      detected = detect
      yaml = persist_yaml(detected)
      {"ok" => true, "dir" => dir, "config_path" => config_path, "written" => true,
       "detected" => detected, "yaml" => yaml, "doctor" => live_doctor, "warnings" => warnings(detected)}
    end

    def config_path
      @config_path ||= output ? File.expand_path(output, dir) : File.join(dir, DEFAULT_CONFIG)
    end

    private

    attr_reader :dir, :output, :env

    def ensure_writable!(force:)
      ensure_directory!
      raise Error, "#{config_path} already exists (pass --force to overwrite)" if File.exist?(config_path) && !force
    end

    def ensure_directory!
      raise Error, "directory does not exist: #{dir}" unless File.directory?(dir)
    end

    def detect
      detector = StackDetector.new(dir, env: env)
      repo_meta = Config::RepoDefaults.inspect_repo(dir)
      docs = detector.instructions(relative_to: File.dirname(config_path))
      detected = detector.commands.merge(repo_meta).merge(detector.runner_info).merge("instructions" => docs)
      attach_orca_runs_dir(detected)
    end

    def attach_orca_runs_dir(detected)
      return detected unless detected["stack"] == "orca_plugin"
      path = OrcaRunsDir.relative_path(dir: dir, config_path: config_path)
      path ? detected.merge("suggested_runs_dir" => path) : detected
    end

    def warnings(detected)
      GitignoreWarning.new(dir: dir, config_path: config_path, git_root: detected["git_root"]).warnings +
        OrcaRunsDir.warnings(detected)
    end

    def persist_yaml(detected)
      yaml = YamlRenderer.render(detected)
      FileUtils.mkdir_p(File.dirname(config_path))
      File.write(config_path, yaml)
      yaml
    end

    def live_doctor
      Doctor.new(config_path: config_path, cwd: dir, env: env).call
    end

    def preview_doctor(yaml)
      cfg = build_preview_config(yaml)
      Doctor.new(config: cfg, cwd: dir, env: env).call
    rescue Error, Workflows::Invalid => error
      {"ok" => false, "checks" => [Doctor::Check.fail("config", summary: "Generated configuration failed validation", detail: error.message)]}
    end

    def build_preview_config(yaml)
      raw = YAML.safe_load(yaml, aliases: false) || {}
      root = File.dirname(config_path)
      merged = Config::RepoDefaults.apply(raw, root: root)
      Config.new(Config::DEFAULTS.merge(merged), relative_to: root, omitted: %w[checks spec_command] - raw.keys)
    end
  end
end
