# frozen_string_literal: true

require_relative "controller"
require_relative "doctor"
require_relative "observer"
require_relative "control/init_actions"
require_relative "control/review"
require_relative "control/project_review"
require_relative "control/restore"
require_relative "control/run_commands"

module Giraffe
  # A trusted caller supplies the config path separately. One JSON request
  # travels over stdin so neither answers nor ticket bodies appear in argv.
  class Control
    class Refusal < Error; end

    MAX_BYTES = 512 * 1024
    MAX_PROJECT_BYTES = 1_000_000

    def self.read(path, input:, dir: nil, cwd: Dir.pwd)
      parsed = parse_body(input.read(MAX_PROJECT_BYTES + 1))
      return InitActions.call(parsed, dir: dir, config_path: path) if InitActions.handles?(parsed)
      from_config(path || Config.discover(dir || cwd), input: parsed)
    end

    def self.from_config(path, input:)
      raise Refusal, "configuration" unless path
      return doctor_from_path(path, input: input) if input.is_a?(Hash) && input["action"] == "doctor"
      new(Config.load(path)).call(input)
    end

    def self.doctor_from_path(path, input:)
      raise Refusal, "invalid" unless input.keys == ["action"]
      Doctor.new(config_path: path).call
    end

    def self.parse_body(body)
      text = body&.dup&.force_encoding(Encoding::UTF_8)
      raise Refusal, "invalid" unless text && text.valid_encoding? && text.bytesize <= MAX_PROJECT_BYTES
      parsed = JSON.parse(text)
      raise Refusal, "invalid" if text.bytesize > MAX_BYTES && !project_payload?(parsed)
      parsed
    end

    def self.project_payload?(data) = data.is_a?(Hash) && data.key?("project") && %w[review start].include?(data["action"])

    def initialize(config)
      @config = config
    end

    def call(input)
      raise Refusal, "invalid" unless input.is_a?(Hash)
      return InitActions.call(input, dir: config["repo"]) if InitActions.handles?(input)
      dispatch_configured(input)
    end

    private

    attr_reader :config

    def dispatch_configured(input)
      return workflows(input) if %w[workflows validate_workflow save_workflow].include?(input["action"])
      return inspect_run(input) if %w[observe artifact restore doctor].include?(input["action"])
      return project_action(input) if %w[review start project_tick].include?(input["action"])
      RunCommands.new(config).change(input)
    end

    def doctor(input)
      raise Refusal, "invalid" unless input.keys == ["action"]
      Doctor.new(config: config).call
    end

    def project_action(input)
      return project_tick(input) if input["action"] == "project_tick"
      input.key?("project") ? ProjectReview.new(config, input: input).call : Review.new(config, input: input).call
    end

    def project_tick(input)
      raise Refusal, "invalid" unless input.keys.sort == %w[action id] && PrGraph::EventLog::UUID.match?(input["id"].to_s)
      run = RunCommands.new(config).open_project(input["id"])
      Project::Driver.new(run).tick
    end

    def inspect_run(input)
      return doctor(input) if input["action"] == "doctor"
      return Restore.new(config).call(input) if input["action"] == "restore"
      return observe(input) if input["action"] == "observe"
      raise Refusal, "invalid" unless input.keys.sort == %w[action artifact_id id]
      Observer::Artifact.new(config["runs_dir"]).read(input["id"], artifact_id: input["artifact_id"])
    end

    def workflows(input)
      library = Workflows::Library.new(config)
      return library.index if input["action"] == "workflows"
      return library.validate(input["template"]) if input["action"] == "validate_workflow"
      library.save(input["template"], expected: input["revision"])
    end

    def observe(input)
      observer = Observer.new(config["runs_dir"])
      result = observer.read(input["id"], after: input["after"]) do |run, snapshot|
        snapshot["actions"] = RunCommands.new(config).available(run, snapshot: snapshot)
      end
      result.merge("project" => Review.project(config).merge("workflows" => Workflows::Library.new(config).choices))
    end
  end
end
