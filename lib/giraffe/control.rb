# frozen_string_literal: true

require_relative "controller"
require_relative "observer"
require_relative "control/review"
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
      return observe(input) if input["action"] == "observe"
      return Review.new(@config, input).call if %w[review start].include?(input["action"])
      RunCommands.new(@config).change(input)
    end

    private

    def observe(input)
      observer = Observer.new(@config["runs_dir"])
      result = observer.read(input["id"], after: input["after"]) do |run, snapshot|
        snapshot["actions"] = RunCommands.new(@config).available(run, snapshot)
      end
      result.merge("project" => Review.project(@config))
    end
  end
end
