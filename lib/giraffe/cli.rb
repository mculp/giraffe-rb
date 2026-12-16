# frozen_string_literal: true

require "optparse"
require_relative "utf8"
require_relative "cli_help"

Giraffe::Utf8.configure!
require_relative "cli_answer"
require_relative "cli_run_target"
require_relative "controller"
require_relative "tickets"
require_relative "graph_view"
require_relative "observer"
require_relative "control"
require_relative "project/cli"
require_relative "proof_preview"

module Giraffe
  class Cli
    include CliHelp
    MUTATIONS = %w[resume promote harness answer approve cancel sync catalog_nodes propose_edit confirm_edit request_changes].freeze
    INSPECTIONS = %w[observe artifact].freeze
    FLAGS = %w[config ticket-file project-file context database ticket destination request-id runs-dir workflow actor].freeze

    def initialize(args, stdin: $stdin)
      @command, *@args = Utf8.args(args)
      @options, @stdin = {}, stdin
    end

    def call
      parse
      puts JSON.pretty_generate(dispatch)
    rescue StandardError => error
      warn JSON.generate(failure(error))
      exit 1
    end

    private

    def failure(error)
      return {"code" => "workflow", "error" => error.message, "location" => error.location}.compact if error.is_a?(Workflows::Invalid)
      return conflict_failure(error) if error.is_a?(Workflows::Conflict)
      return {"code" => error.message} if error.is_a?(Control::Refusal) || error.is_a?(Observer::Artifact::Unavailable)
      {"path" => (@run || @controller&.run)&.path, "error" => error.message}.compact
    end

    def conflict_failure(error)
      message = error.message unless error.message == error.class.name
      {"code" => "workflow_conflict", "error" => message}.compact
    end

    def parse
      @parser = OptionParser.new(USAGE) { |opts| flags(opts) }
      @parser.parse!(@args)
      help if !@command || %w[-h --help].include?(@command)
      validate
      @controller = Controller.new(@options)
    end

    def flags(opts)
      FLAGS.each { |key| opts.on("--#{key} VALUE") { |v| @options[key.tr("-", "_").to_sym] = v } }
      %w[dry-run background keep-edits discard-edits].each { |key| opts.on("--#{key}") { @options[key.tr("-", "_").to_sym] = true } }
      %w[after expected-revision extra-turns].each { |key| opts.on("--#{key} N", Integer) { |v| @options[key.tr("-", "_").to_sym] = v } }
      CliAnswer.flags(opts, @options)
      opts.on("-h", "--help") { help }
    end

    def validate
      start_flags
      raise Error, "--runs-dir requires observe or artifact" if @options[:runs_dir] && !INSPECTIONS.include?(@command)
      return if MUTATIONS.include?(@command) || %w[start project_start project_tick].include?(@command)
      raise Error, "request flags require a write command" if @options[:request_id] || @options[:expected_revision]
    end

    def start_flags
      raise Error, "--workflow requires start" if @options[:workflow] && !%w[start project_start].include?(@command)
      raise Error, "--background requires start, resume or promote" if @options[:background] && !%w[start resume promote project_start].include?(@command)
      raise Error, "--dry-run requires start" if @options[:dry_run] && @command != "start"
      ResumeRecovery.check!(@command, raw: @options)
      CliAnswer.check!(@command, @options)
    end

    def help(code = 0) = (puts(@parser); exit(code))

    def dispatch
      return Control.read(@options[:config], $stdin) if @command == "control"
      return Project::Cli.new(command: @command, args: @args, options: @options).call if Project::Cli::COMMANDS.include?(@command)
      return start if @command == "start"
      @command == "restore" ? restore : dispatch_existing
    end

    def dispatch_existing = INSPECTIONS.include?(@command) ? inspect_directory : existing

    def start
      config = Config.load(@options[:config], overrides: @options[:dry_run] ? {"dry_run" => true} : {})
      config = config.pinned(Workflows::Library.new(config).resolve(@options[:workflow]))
      ticket = Tickets.load(identifier: @args.shift, file: @options[:ticket_file])
      return @controller.start(config, ticket) unless config["dry_run"]
      config.data.slice("repo", "base", "checks", "screen_checks").merge("status" => "dry_run", "ticket" => ticket["id"], "steps" => config["workflow_snapshot"]["steps"])
    end

    def inspect_directory
      directory = @options.fetch(:runs_dir) { raise Error, "--runs-dir is required" }
      return artifact(directory) if @command == "artifact"
      raise Error, "expected one run ID" if @args.size > 1
      raise Error, "--after requires a run ID" if @args.empty? && @options[:after]
      Observer.new(directory).read(@args.first, after: @options[:after])
    end

    def artifact(directory)
      raise Error, "expected a run ID and artifact ID" unless @args.size == 2 && @options.keys == [:runs_dir]
      run_id, artifact_id = @args
      Observer::Artifact.new(directory).read(run_id, artifact_id: artifact_id)
    end

    def existing
      help(1) unless (MUTATIONS + %w[graph events status preview_proof]).include?(@command)
      @run = CliRunTarget.load(@args.shift, config_path: @options[:config])
      return ProofPreview.call(@run) if @command == "preview_proof"
      return CliAnswer.new(@options, stdin: @stdin).call(@run, @controller, @args) { display(GraphView.new(@run)) } if @command == "answer"
      (@controller.change(@run, @command, @args) if MUTATIONS.include?(@command)) || display(GraphView.new(@run))
    end

    def display(view)
      return view.events(after: @options.fetch(:after, 0)) if @command == "events"
      return view.snapshot if @command == "graph"
      graph = view.snapshot
      {"path" => @run.path, "status" => graph["status"], "questions" => @run.state["questions"], "error" => @run.state["error"],
       "cancel_requested" => @run.cancel_requested?, "graph" => graph, "sync" => graph["storage"]}
    end

    def restore
      id = @args.shift || raise(Error, "run ID is required")
      raise Error, "--destination is required" unless @options[:destination]
      path, state = Run.restore(id, where: @options.slice(:context, :database), **@options.slice(:ticket, :destination))
      {"path" => path, "status" => "restored", "run_id" => id, "revision" => state["revision"], "note" => "Restored read-only for inspection; it cannot be resumed here, and the original repository and worktree are not required."}
    end
  end
end
