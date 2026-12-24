# frozen_string_literal: true

require_relative "utf8"

Giraffe::Utf8.configure!
require_relative "cli_options"
require_relative "cli_run_target"
require_relative "cli_run_view"
require_relative "cli_inspection"
require_relative "controller"
require_relative "completion"
require_relative "tickets"
require_relative "control"
require_relative "doctor"
require_relative "init"
require_relative "runs"
require_relative "project/cli"
require_relative "proof_preview"

module Giraffe
  class Cli
    include CliHelp
    MUTATIONS = CliOptions::MUTATIONS
    INSPECTIONS = CliOptions::INSPECTIONS

    def initialize(args, stdin: $stdin)
      @parser = CliOptions.new(args)
      @stdin = stdin
    end

    def call
      @request = parser.parse
      standalone? ? run_standalone : puts(JSON.pretty_generate(Completion.finish(command, run: active_run, result: execute)))
    rescue StandardError => error
      warn JSON.generate(failure(error))
      exit 1
    end

    private

    attr_reader :parser, :request, :controller, :run, :stdin

    def command = request&.command
    def active_run = run || controller&.run
    def args = request.args
    def options = request.options

    def standalone? = %w[doctor init runs].include?(command)

    def run_standalone
      {"doctor" => Doctor, "init" => Init, "runs" => Runs}.fetch(command).run_cli(options)
    end

    def execute
      @controller = Controller.new(options)
      dispatch
    end

    def failure(error)
      return {"code" => "workflow", "error" => error.message, "location" => error.location}.compact if error.is_a?(Workflows::Invalid)
      return conflict_failure(error) if error.is_a?(Workflows::Conflict)
      return {"code" => error.message} if error.is_a?(Control::Refusal) || error.is_a?(Observer::Artifact::Unavailable)
      {"path" => (run || controller&.run)&.path, "error" => error.message}.compact
    end

    def conflict_failure(error)
      message = error.message unless error.message == error.class.name
      {"code" => "workflow_conflict", "error" => message}.compact
    end

    def dispatch
      return Control.read(options[:config], input: $stdin, dir: options[:dir]) if command == "control"
      return Project::Cli.new(command: command, args: args, options: options).call if Project::Cli::COMMANDS.include?(command)
      return CliInspection.new(request).call if INSPECTIONS.include?(command)
      return start if command == "start"
      command == "restore" ? restore : existing
    end

    def start
      config = Config.load(start_config_path, overrides: options[:dry_run] ? {"dry_run" => true} : {})
      config = config.pinned(Workflows::Library.new(config).resolve(options[:workflow]))
      ticket = Tickets.load(identifier: args.shift, file: options[:ticket_file])
      return controller.start(config, ticket: ticket) unless config["dry_run"]
      config.data.slice("repo", "base", "checks", "screen_checks").merge("status" => "dry_run", "ticket" => ticket["id"], "steps" => config["workflow_snapshot"]["steps"])
    end

    def start_config_path
      path = options[:config]
      path.nil? ? Config.discover : path
    end

    def existing
      parser.help(1) unless (MUTATIONS + %w[graph events status preview_proof]).include?(command)
      @run = CliRunTarget.load(args.shift, config_path: options[:config])
      return ProofPreview.call(run) if command == "preview_proof"
      return answer if command == "answer"
      (controller.change(run, command: command, args: args) if MUTATIONS.include?(command)) || display
    end

    def answer
      CliAnswer.new(options, stdin: stdin).call(run, controller: controller, args: args) { display }
    end

    def display
      view = CliRunView.new(run)
      return view.events(after: options.fetch(:after, 0)) if command == "events"
      return view.graph if command == "graph"
      view.status(command: command)
    end

    def restore
      id = args.shift || raise(Error, "run ID is required")
      raise Error, "--destination is required" unless options[:destination]
      path, state = Run.restore(id, where: options.slice(:context, :database), **options.slice(:ticket, :destination))
      {"path" => path, "status" => "restored", "run_id" => id, "revision" => state["revision"], "note" => "Restored read-only for inspection; it cannot be resumed here, and the original repository and worktree are not required."}
    end
  end
end
