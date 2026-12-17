# frozen_string_literal: true

require_relative "controller/execution"
require_relative "controller/request"
require_relative "controller/editing"
require_relative "workflows/approval"
require_relative "run_summary"

module Giraffe
  # All clients use the same admission, receipt, and execution methods.
  class Controller
    READ_ONLY_EDITS = Editing::READS
    EDIT_COMMANDS = (Editing::COMMANDS + %w[request_changes]).freeze
    Change = Data.define(:name, :arguments)

    attr_reader :run

    def initialize(options)
      @background = options[:background]
      request_id = options.fetch(:request_id, nil) || (SecureRandom.uuid if background)
      actor = options.compact.fetch(:actor, Workflows::Approval::DEFAULT_ACTOR)
      @authority = Request::Authority.new(actor: actor, id: request_id, revision: options[:expected_revision])
      @recovery_options = ResumeRecovery.options(options)
    end

    def start(config, ticket:)
      raise Error, "start has no previous revision" if authority.revision
      request = Request.new(config["runs_dir"], id: authority.id, payload: ["start", config.data, ticket, background])
      id = request.once(SecureRandom.uuid) { |run_id| create(config, ticket: ticket, run_id: run_id) }
      @run = Run.load(File.join(config["runs_dir"], id, "run.jsonl")) unless run&.id == id
      result
    end

    def change(run, command:, args:, &admit)
      @run, @editing = run, nil
      run.check_writable!
      change = Change.new(name: command, arguments: args)
      return read_edit(change, &admit) if READ_ONLY_EDITS.include?(command)
      finish(change, outcome: write_change(change, &admit))
    end

    private

    attr_reader :authority, :background, :recovery_options

    def read_edit(change)
      ResumeRecovery.check!(change.name, raw: recovery_options)
      yield if block_given?
      editing.apply(change.name, args: change.arguments).merge("request_id" => authority.id).compact
    end

    def write_change(change, &admit)
      outcome = nil
      request = Request.new(run.directory, id: authority.id, payload: fingerprint(change))
      request.once(run.id, admit: -> { admissible!(change.name) }) { outcome = apply(change, &admit) }
      outcome
    end

    def finish(change, outcome:)
      run.reload!
      return edit_result(change, outcome: outcome) if EDIT_COMMANDS.include?(change.name)
      result if background
    end

    # The recovery arguments are part of the request receipt, including when a request is retried.
    def fingerprint(change)
      ResumeRecovery.check!(change.name, raw: recovery_options)
      [run.id, change.name, change.arguments, authority.revision, background, *[recovery_options].reject(&:empty?)]
    end

    def admissible!(command)
      ResumeRecovery.new(run, options: recovery_options).validate! if recovery_options.any?
      return unless command == "promote"
      run.reload!.expect!(authority.revision)
      Workflows::Promotion.validate!(run)
    end

    def create(config, ticket:, run_id:)
      @run = Run.start(config, ticket: ticket, id: run_id, deferred: background)
      execution.start
      run.id
    end

    def apply(change)
      yield if block_given?
      return delivery(change.name) if %w[resume harness promote].include?(change.name)
      return answer(change.arguments) if change.name == "answer"
      return decide(change.arguments.first, &:accept!) if change.name == "approve"
      EDIT_COMMANDS.include?(change.name) ? editing.apply(change.name, args: change.arguments) : maintenance(change.name)
    end

    def delivery(command)
      command == "promote" ? execution.promote : execution.resume
    end

    def editing = @editing ||= Editing.new(run, authority: authority, decide: method(:decide))

    def edit_result(change, outcome:)
      outcome ||= editing.replay(change.name, args: change.arguments)
      outcome.merge("request_id" => authority.id).compact
    end

    def maintenance(command)
      return run.cancel(expected_revision: authority.revision) if command == "cancel"
      return run.lock(expected_revision: authority.revision) { run.sync } if command == "sync"
      raise Error, "unknown command"
    end

    def answer(args)
      return run.answer_batch(args, expected_revision: authority.revision) { run.sync } if args.first.is_a?(Array)
      run.answer(args.first, text: args.drop(1).join(" "), expected_revision: authority.revision) { run.sync }
    end

    def decide(id)
      run.lock(expected_revision: authority.revision) do
        run.check_cancelled!
        yield Workflows::Approval.new(run, id: id, actor: authority.actor, request_id: authority.id)
        run.sync
      end
    end

    def execution
      mode = background ? Execution::Detached : Execution::Foreground
      writer = mode.new(run, revision: authority.revision)
      Execution.new(run, authority: authority, writer: writer, recovery_options: recovery_options)
    end

    def result
      handle = {"path" => run.path, "run_id" => run.id, "request_id" => authority.id}.compact
      return handle.merge("status" => "accepted") if background
      handle.merge(run.state.slice("status", "questions"), "sync" => run.store.sync_status, "completion" => RunSummary.for(run))
    end
  end
end
