# frozen_string_literal: true

require_relative "controller/background"
require_relative "controller/request"
require_relative "controller/editing"
require_relative "resume_recovery"
require_relative "workflows/approval"
require_relative "workflows/promotion"

module Giraffe
  # Both foreground and background commands go through the same harness. A
  # client may request work. It still cannot supply an arbitrary graph; the only
  # change it can ask for is a validated insertion (Workflows::Edit). Every
  # surface (panel, CLI, natural language) reaches the same validator, and a
  # confirmed insertion is committed as a linked per-run revision.
  class Controller
    READ_ONLY_EDITS = Editing::READS
    EDIT_COMMANDS = (Editing::COMMANDS + %w[request_changes]).freeze

    attr_reader :run

    def initialize(options)
      @actor, @background, @revision = options.values_at(:actor, :background, :expected_revision)
      @request_id = options[:request_id] || (SecureRandom.uuid if @background)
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
      @run, @applied, @editing = run, false, nil
      @run.check_writable!
      return read_edit(command, args, &admit) if READ_ONLY_EDITS.include?(command)
      Request.new(run.directory, @request_id, fingerprint(command, args)).once(run.id, admit: -> { admissible!(command) }) { apply(command, args, &admit) }
      finish(command, args)
    end

    private

    def read_edit(command, args)
      ResumeRecovery.check!(command, raw: @recovery)
      yield if block_given?
      editing.apply(command, args).merge("request_id" => @request_id).compact
    end

    def finish(command, args)
      @run.reload!
      return edit_result(command, args) if EDIT_COMMANDS.include?(command)
      result if @background
    end

    # Only the stateless check runs here; recovery options are part of what a retried request must repeat.
    def fingerprint(command, args)
      ResumeRecovery.check!(command, raw: @recovery)
      [@run.id, command, args, @revision, @background, *[@recovery].reject(&:empty?)]
    end

    # State-dependent validation, run only for a new request (a replay returns the saved result instead).
    def admissible!(command)
      ResumeRecovery.new(@run, options: @recovery).validate! if @recovery.any?
      (@run.reload!.expect!(@revision); Workflows::Promotion.validate!(@run)) if command == "promote"
    end

    def create(config, ticket, run_id)
      @run = Run.start(config, ticket: ticket, id: run_id, deferred: @background)
      execute(initial: true)
      @run.id
    end

    def apply(command, args)
      yield if block_given?
      return execute(promote: command == "promote") if %w[resume harness promote].include?(command)
      return answer(args) if command == "answer"
      return approve(args.first) if command == "approve"
      EDIT_COMMANDS.include?(command) ? edit(command, args) : maintenance(command)
    end

    def editing = @editing ||= Editing.new(@run, {actor: @actor, request_id: @request_id, expected_revision: @revision}, decide: method(:decide))

    def edit(command, args) = (@applied = true; @outcome = editing.apply(command, args))

    def edit_result(command, args)
      @outcome = editing.replay(command, args) unless @applied
      @outcome.merge("request_id" => @request_id).compact
    end

    def maintenance(command)
      return @run.cancel(expected_revision: @revision) if command == "cancel"
      return @run.lock(expected_revision: @revision) { @run.sync } if command == "sync"
      raise Error, "unknown command"
    end

    def answer(args)
      return @run.answer_batch(args, expected_revision: @revision) { @run.sync } if args.first.is_a?(Array)
      @run.answer(args.first, text: args.drop(1).join(" "), expected_revision: @revision) { @run.sync }
    end

    def approve(id) = decide(id, &:accept!)

    def decide(id)
      @run.lock(expected_revision: @revision) do
        @run.check_cancelled!
        yield Workflows::Approval.new(@run, id: id, actor: @actor, request_id: @request_id)
        @run.sync
      end
    end

    def execute(initial: false, promote: false)
      prepare = promote ? -> { promote_workflow! } : recovery
      return Harness.new(@run).run(expected_revision: @revision, &prepare) unless @background
      Background.launch(@run, handed_revision(prepare), initial: initial)
    end

    def promote_workflow! = Workflows::Promotion.promote!(@run, actor: @actor || Workflows::Approval::DEFAULT_ACTOR, request_id: @request_id || SecureRandom.uuid)

    # Recorded under the writer lock, before the harness runs. A background launch records first, then hands over the new revision.
    def recovery
      recovering = ResumeRecovery.new(@run, options: @recovery)
      return unless recovering.pending?
      -> { recovering.call }
    end

    def handed_revision(prepare)
      return @revision unless prepare
      @run.lock(expected_revision: @revision) { prepare.call }
      @run.state.fetch("revision")
    end

    def result
      handle = {"path" => @run.path, "run_id" => @run.id, "request_id" => @request_id}.compact
      return handle.merge("status" => "accepted") if @background
      handle.merge(@run.state.slice("status", "questions"), "sync" => @run.store.sync_status)
    end
  end
end
