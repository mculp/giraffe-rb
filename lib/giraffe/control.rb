# frozen_string_literal: true

require_relative "controller"
require_relative "observer"
require_relative "control/review"
require_relative "control/project_review"
require_relative "control/run_commands"

module Giraffe
  # A trusted caller supplies the config path separately. One JSON request
  # travels over stdin so neither answers nor ticket bodies appear in argv.
  class Control
    class Refusal < Error; end

    MAX_BYTES = 512 * 1024

    def self.read(path, input)
      raise Refusal, "configuration" unless path
      body = input.read(MAX_BYTES + 1)
      raise Refusal, "invalid" unless body && body.bytesize <= MAX_BYTES
      new(Config.load(path)).call(JSON.parse(body))
    end

    def initialize(config)
      @config = config
    end

    def call(input)
      raise Refusal, "invalid" unless input.is_a?(Hash)
      return workflows(input) if %w[workflows validate_workflow save_workflow].include?(input["action"])
      return inspect_run(input) if %w[observe artifact].include?(input["action"])
      return project_action(input) if %w[review start project_tick].include?(input["action"])
      RunCommands.new(@config).change(input)
    end

    private

    def project_action(input)
      return project_tick(input) if input["action"] == "project_tick"
      input.key?("project") ? ProjectReview.new(@config, input).call : Review.new(@config, input).call
    end

    def project_tick(input)
      raise Refusal, "invalid" unless input.keys.sort == %w[action id] && PrGraph::EventLog::UUID.match?(input["id"].to_s)
      run = Run.load(File.join(@config["runs_dir"], input["id"], "run.jsonl"))
      run.check_writable!
      Project::Driver.new(run).tick
    end

    def inspect_run(input)
      return observe(input) if input["action"] == "observe"
      raise Refusal, "invalid" unless input.keys.sort == %w[action artifact_id id]
      Observer::Artifact.new(@config["runs_dir"]).read(input["id"], input["artifact_id"])
    end

    def workflows(input)
      library = Workflows::Library.new(@config)
      return library.index if input["action"] == "workflows"
      return library.validate(input["template"]) if input["action"] == "validate_workflow"
      library.save(input["template"], input["revision"])
    end

    def observe(input)
      observer = Observer.new(@config["runs_dir"])
      result = observer.read(input["id"], after: input["after"]) do |run, snapshot|
        snapshot["actions"] = RunCommands.new(@config).available(run, snapshot)
      end
      result.merge("project" => Review.project(@config).merge("workflows" => Workflows::Library.new(@config).choices))
    end
  end
end
