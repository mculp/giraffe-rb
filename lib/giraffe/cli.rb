# frozen_string_literal: true

require "optparse"
require_relative "controller"
require_relative "tickets"
require_relative "graph_view"
require_relative "observer"
require_relative "control"

module Giraffe
  class Cli
    USAGE = <<~TEXT.freeze
      Usage: giraffe start TICKET --config FILE [--ticket-file FILE] [--dry-run | --background]
             giraffe resume RUN.jsonl [--background]
             giraffe status|graph|events|harness|sync|cancel RUN.jsonl
             giraffe answer RUN.jsonl QUESTION_ID ANSWER
             giraffe observe [RUN_ID] --runs-dir DIR [--after SEQ]
             giraffe control --config FILE < request.json
             giraffe restore RUN_ID --context REF --ticket ID --destination DIR
             giraffe restore RUN_ID --database PATH --ticket ID --destination DIR
      Use --request-id ID on start, resume, harness, answer, cancel or sync for safe retries.
      Use --expected-revision N on changes to an existing run to reject stale commands.
    TEXT
    MUTATIONS = %w[resume harness answer cancel sync].freeze
    FLAGS = %w[config ticket-file context database ticket destination request-id runs-dir].freeze

    def initialize(args)
      @command = args.shift
      @args, @options = args, {}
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
      return {"code" => error.message} if error.is_a?(Control::Refusal)
      {"path" => (@run || @controller&.run)&.path, "error" => error.message}.compact
    end

    def parse
      @parser = OptionParser.new { |opts| flags(opts) }
      @parser.parse!(@args)
      help if !@command || %w[-h --help].include?(@command)
      validate
      @controller = Controller.new(@options)
    end

    def flags(opts)
      opts.banner = USAGE
      FLAGS.each { |key| opts.on("--#{key} VALUE") { |v| @options[key.tr("-", "_").to_sym] = v } }
      %w[dry-run background].each { |key| opts.on("--#{key}") { @options[key.tr("-", "_").to_sym] = true } }
      %w[after expected-revision].each { |key| opts.on("--#{key} N", Integer) { |v| @options[key.tr("-", "_").to_sym] = v } }
      opts.on("-h", "--help") { help }
    end

    def validate
      raise Error, "--runs-dir requires observe" if @options[:runs_dir] && @command != "observe"
      raise Error, "--background requires start or resume" if @options[:background] && !%w[start resume].include?(@command)
      raise Error, "--dry-run requires start" if @options[:dry_run] && @command != "start"
      return if MUTATIONS.include?(@command) || @command == "start"
      raise Error, "request flags require a write command" if @options[:request_id] || @options[:expected_revision]
    end

    def help(code = 0)
      puts @parser
      exit code
    end

    def dispatch
      return Control.read(@options[:config], $stdin) if @command == "control"
      return start if @command == "start"
      return restore if @command == "restore"
      return observe if @command == "observe"
      existing
    end

    def start
      config = Config.load(@options[:config], overrides: @options[:dry_run] ? {"dry_run" => true} : {})
      ticket = Tickets.load(identifier: @args.shift, file: @options[:ticket_file])
      return @controller.start(config, ticket) unless config["dry_run"]
      config.data.slice("repo", "base", "checks", "screen_checks").merge("status" => "dry_run", "ticket" => ticket["id"], "steps" => Harness::ORDER)
    end

    def observe
      directory = @options.fetch(:runs_dir) { raise Error, "--runs-dir is required" }
      raise Error, "expected one run ID" if @args.size > 1
      raise Error, "--after requires a run ID" if @args.empty? && @options[:after]
      Observer.new(directory).read(@args.first, after: @options[:after])
    end

    def existing
      help(1) unless (MUTATIONS + %w[graph events status]).include?(@command)
      @run = Run.load(@args.shift || raise(Error, "run path is required"))
      result = @controller.change(@run, @command, @args) if MUTATIONS.include?(@command)
      result || display(GraphView.new(@run))
    end

    def display(view)
      return view.events(after: @options.fetch(:after, 0)) if @command == "events"
      return view.snapshot if @command == "graph"
      graph = view.snapshot
      {"path" => @run.path, "status" => @run.state["status"], "questions" => @run.state["questions"], "error" => @run.state["error"],
       "cancel_requested" => @run.cancel_requested?, "graph" => graph, "sync" => graph["storage"]}
    end

    def restore
      id = @args.shift || raise(Error, "run ID is required")
      %i[ticket destination].each { |key| raise Error, "--#{key} is required" unless @options[key] }
      path, state = Run.restore(id, where: @options.slice(:context, :database), **@options.slice(:ticket, :destination))
      {"path" => path, "status" => "restored", "revision" => state["revision"], "note" => "Repository and worktree paths must still exist; cross-host relocation is not implemented."}
    end
  end
end
