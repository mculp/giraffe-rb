# frozen_string_literal: true

require_relative "config"
require_relative "items"
require_relative "observer"

module Giraffe
  class CliInspection
    def initialize(request)
      @request = request
    end

    def call
      return project_items if request.command == "items"
      directory = request.options.fetch(:runs_dir) { raise Error, "--runs-dir is required" }
      return artifact(directory) if request.command == "artifact"
      observe(directory)
    end

    private

    attr_reader :request

    def observe(directory)
      raise Error, "expected one run ID" if request.args.size > 1
      raise Error, "--after requires a run ID" if request.args.empty? && request.options[:after]
      Observer.new(directory).read(request.args.first, after: request.options[:after])
    end

    def artifact(directory)
      raise Error, "expected a run ID and artifact ID" unless request.args.size == 2 && request.options.keys == [:runs_dir]
      run_id, artifact_id = request.args
      Observer::Artifact.new(directory).read(run_id, artifact_id: artifact_id)
    end

    def project_items
      raise Error, "expected one run ID" unless request.args.size == 1
      config = request.options[:config] ? Config.load(request.options[:config]) : nil
      directory = request.options.fetch(:runs_dir) { config&.[]("runs_dir") }
      raise Error, "--runs-dir or --config is required" unless directory
      Items::Projection.new(directory, config: config).call(request.args.first, at_revision: request.options[:at_revision])
    end
  end
end
