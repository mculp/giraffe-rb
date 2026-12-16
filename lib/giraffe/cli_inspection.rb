# frozen_string_literal: true

require_relative "observer"

module Giraffe
  class CliInspection
    def initialize(request)
      @request = request
    end

    def call
      directory = request.options.fetch(:runs_dir) { raise Error, "--runs-dir is required" }
      return artifact(directory) if request.command == "artifact"
      raise Error, "expected one run ID" if request.args.size > 1
      raise Error, "--after requires a run ID" if request.args.empty? && request.options[:after]
      Observer.new(directory).read(request.args.first, after: request.options[:after])
    end

    private

    attr_reader :request

    def artifact(directory)
      raise Error, "expected a run ID and artifact ID" unless request.args.size == 2 && request.options.keys == [:runs_dir]
      run_id, artifact_id = request.args
      Observer::Artifact.new(directory).read(run_id, artifact_id: artifact_id)
    end
  end
end
