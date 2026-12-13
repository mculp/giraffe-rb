# frozen_string_literal: true

require_relative "controller/background"
require_relative "controller/request"
require_relative "workflows/approval"

module Giraffe
  # Both foreground and background commands go through the same harness. A
  # client may request work, but can never specify a graph transition.
  class Controller
    attr_reader :run

    def initialize(options)
      @background = options[:background]
      @request_id = options[:request_id] || (SecureRandom.uuid if @background)
      @revision = options[:expected_revision]
    end

    def start(config, ticket)
      raise Error, "start has no previous revision" if @revision
      request = Request.new(config["runs_dir"], @request_id, ["start", config.data, ticket, @background])
      id = request.once(SecureRandom.uuid) { |run_id| create(config, ticket, run_id) }
      @run = Run.load(File.join(config["runs_dir"], id, "run.jsonl")) unless @run&.id == id
      result
    end

    def change(run, command, args, &admit)
      @run = run
      request = Request.new(run.directory, @request_id, [run.id, command, args, @revision, @background])
      request.once(run.id) { apply(command, args, &admit) }
      @run.reload!
      result if @background
    end

    private

    def create(config, ticket, run_id)
      @run = Run.start(config, ticket, id: run_id, deferred: @background)
      execute(initial: true)
      @run.id
    end

    def apply(command, args)
      yield if block_given?
      return execute if %w[resume harness].include?(command)
      return answer(args) if command == "answer"
      return approve(args.first) if command == "approve"
      maintenance(command)
    end

    def maintenance(command)
      return @run.cancel(expected_revision: @revision) if command == "cancel"
      return @run.lock(expected_revision: @revision) { @run.sync } if command == "sync"
      raise Error, "unknown command"
    end

    def answer(args)
      @run.answer(args.first, args.drop(1).join(" "), expected_revision: @revision) { @run.sync }
    end

    def approve(id)
      @run.lock(expected_revision: @revision) do
        @run.check_cancelled!
        Workflows::Approval.new(@run, id).accept!
        @run.sync
      end
    end

    def execute(initial: false)
      return Harness.new(@run).run(expected_revision: @revision) unless @background
      Background.launch(@run, @revision, initial: initial)
    end

    def result
      handle = {"path" => @run.path, "run_id" => @run.id, "request_id" => @request_id}.compact
      return handle.merge("status" => "accepted") if @background
      handle.merge(@run.state.slice("status", "questions"), "sync" => @run.store.sync_status)
    end
  end
end
