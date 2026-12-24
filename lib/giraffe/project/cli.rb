# frozen_string_literal: true

require "json"
require_relative "../config"
require_relative "../tickets/https"
require_relative "../tickets/linear"
require_relative "driver"
require_relative "pinned_snapshot"
require_relative "preview"
require_relative "runner"

module Giraffe
  module Project
    # CLI entry helpers for project_preview, project_start, project_tick and project_run.
    class Cli
      COMMANDS = %w[project_preview project_start project_tick project_run].freeze

      def initialize(command:, args:, options:)
        @command, @args, @options = command, args, options
      end

      def call
        return Driver.new(existing).tick if command == "project_tick"
        return run_to_end if command == "project_run"
        command == "project_preview" ? preview : start
      end

      private

      attr_reader :command, :args, :options

      def preview = Preview.build(load_project)

      def start
        graph = preview
        raise Error, "project graph is not schedulable" unless graph["schedulable"]
        run = create_project_run(graph)
        result = Driver.new(run).tick
        {"path" => run.path, "run_id" => run.id, "status" => run.reload!.state["status"], "tick" => result}
      end

      def create_project_run(graph)
        config = load_config
        raise Error, "this configuration only permits a dry run" if config["dry_run"]
        raise Error, "project snapshot exceeds #{PinnedSnapshot::MAX_GRAPH_BYTES} bytes" unless PinnedSnapshot.fits?(graph)
        Run.start(config, ticket: ticket_for(graph), deferred: true, kind: "project").tap { |run| PinnedSnapshot.pin(run, graph: graph) }
      end

      def run_to_end = Runner.new(existing, pause: Runner.every(options.fetch(:interval, Runner::INTERVAL))).call

      def existing
        Run.load(args.shift || raise(Error, "run path is required")).tap(&:check_writable!)
      end

      def load_config
        config = Config.load(options.fetch(:config) { Config.discover })
        config.pinned(Workflows::Library.new(config).resolve(options[:workflow]))
      end

      def load_project
        return JSON.parse(File.read(options[:project_file], encoding: Encoding::UTF_8)) if options[:project_file]
        id = args.shift || raise(Error, "project ID or --project-file is required")
        Tickets::LinearProject.new(id, http: Tickets::Https.new, env: ENV).fetch
      end

      def ticket_for(graph)
        meta = graph["project"].is_a?(Hash) ? graph["project"] : {}
        id = meta["id"].then { |value| value ? value.to_s : "PROJECT" }
        title = meta["name"].then { |value| value ? value.to_s : "Project" }
        {"id" => id, "title" => title, "description" => "Linear project #{meta['name']}", "url" => meta["url"]}.compact
      end
    end
  end
end
