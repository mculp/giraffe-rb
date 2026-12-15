# frozen_string_literal: true

require_relative "controller/background"
require_relative "controller/request"
require_relative "resume_recovery"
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
      @recovery = ResumeRecovery.options(options)
    end

    def start(config, ticket)
      raise Error, "start has no previous revision" if @revision
      request = Request.new(config["runs_dir"], @request_id, ["start", config.data, ticket, @background])
      id = request.once(SecureRandom.uuid) { |run_id| create(config, ticket, run_id) }
      @run = Run.load(File.join(config["runs_dir"], id, "run.jsonl")) unless @run&.id == id
      result
    end

    def change(run, command, args, &admit)
      (@run = run).check_writable!
      request = Request.new(run.directory, @request_id, fingerprint(command, args))
      request.once(run.id, admit: -> { admissible! }) { apply(command, args, &admit) }
      @run.reload!
      result if @background
    end

    private

    # Only the stateless check runs here; recovery options are part of what a retried request must repeat.
    def fingerprint(command, args)
      ResumeRecovery.check!(command, @recovery)
      [@run.id, command, args, @revision, @background, *[@recovery].reject(&:empty?)]
    end

    # State-dependent validation, run only for a new request (a replay returns the saved result instead).
    def admissible!
      ResumeRecovery.new(@run, @recovery).validate! if @recovery.any?
    end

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
      return Harness.new(@run).run(expected_revision: @revision, &recovery) unless @background
      Background.launch(@run, handed_revision, initial: initial)
    end

    # Recorded under the writer lock, before the harness runs. A background launch records first, then hands over the new revision.
    def recovery
      recovering = ResumeRecovery.new(@run, @recovery)
      return unless recovering.pending?
      -> { recovering.call }
    end

    def handed_revision
      return @revision unless recovery
      @run.lock(expected_revision: @revision) { recovery.call }
      @run.state.fetch("revision")
    end

    def result
      handle = {"path" => @run.path, "run_id" => @run.id, "request_id" => @request_id}.compact
      return handle.merge("status" => "accepted") if @background
      handle.merge(@run.state.slice("status", "questions"), "sync" => @run.store.sync_status)
    end
  end
end
