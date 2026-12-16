# frozen_string_literal: true

require_relative "config"
require_relative "observer/catalog"
require_relative "run"

module Giraffe
  # Resolves a CLI run target from either a run.jsonl file path or a run UUID paired with --config.
  module CliRunTarget
    def self.load(target, config_path: nil)
      raise Error, "run path is required" if target.nil? || target.empty?
      return Run.load(target) if File.exist?(target) || !PrGraph::EventLog::UUID.match?(target)
      raise Error, "--config is required when passing a run ID" unless config_path
      Run.load(resolve_path(target, config_path: config_path))
    end

    def self.resolve_path(run_id, config_path:)
      catalog = Observer::Catalog.new(Config.load(config_path)["runs_dir"])
      catalog.rows
      catalog.open(run_id).path
    end
    private_class_method :resolve_path
  end
end
