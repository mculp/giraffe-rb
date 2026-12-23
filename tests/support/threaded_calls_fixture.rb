# frozen_string_literal: true

# Model calls whose runner answers on whichever thread asks, after a delay each test chooses.
module ThreadedCallsFixture
  SPEC_AUDIT = {"questions" => [], "specs" => []}.freeze

  class ThreadedRunner
    attr_reader :tasks

    def initialize(concurrent: true, costs: {}, **entries)
      @concurrent, @costs, @entries, @tasks = concurrent, costs, entries, Queue.new
    end

    def concurrent? = concurrent
    def model_for(_task) = "stub"

    def call(task)
      tasks << task
      {"output" => entries.fetch(task.step.to_sym).call(task), "usage" => {"cost_usd" => costs.fetch(task.step, 0.25), "turns" => 1}}
    end

    def limits = Array.new(tasks.size) { tasks.pop }.to_h { |task| [task.step, task.budget_usd] }

    private

    attr_reader :concurrent, :costs, :entries
  end

  private

  def audits(review: 0.25, spec_audit: 0.25, **options)
    ThreadedRunner.new(**options, review: slow(CoreModelRunnerFixture::REVIEW, delay: review), spec_audit: slow(SPEC_AUDIT, delay: spec_audit))
  end

  # Each call returns only once the other has started, so calls made in turn time out.
  def meeting_runner
    review, spec_audit = Queue.new, Queue.new
    ThreadedRunner.new(review: meet(CoreModelRunnerFixture::REVIEW, arrived: review, other: spec_audit), spec_audit: meet(SPEC_AUDIT, arrived: spec_audit, other: review))
  end

  def meet(output, arrived:, other:)
    ->(_task) { arrived.push(true) && other.pop(timeout: 10) ? output : raise(Giraffe::CommandLimit, "the other call never started") }
  end

  def slow(output, delay: 0.25) = ->(_task) { sleep(delay) && output }
  def model(run, runner:, guard: nil) = Giraffe::Model.new(run, runner: runner, git: CoreModelRunnerFixture::StillGit.new, guard: guard)
  def both(model) = model.alongside(asked("spec_audit")) { [model.call(asked("review")), model.call(asked("spec_audit"))] }

  # Both calls, with the review's first answer refused.
  def refused_once(model)
    seen = 0
    accept = ->(_) { (seen += 1) == 1 ? raise(Giraffe::InvalidOutput, "try again") : :accepted }
    model.alongside(asked("spec_audit")) { [model.call(asked("review"), &accept), model.call(asked("spec_audit"))] }
  end

  def in_threads(count, &work) = Array.new(count) { |index| Thread.new(index, &work) }.each(&:join)

  def settle(ledger, writer:, number:)
    request = asked("review", unit: "#{writer}-#{number}")
    reservation = ledger.reserve("#{writer}-#{number}", request: request, limit: 3.0, model: "stub")
    ledger.finished(reservation, usage: {"cost_usd" => 0.5})
  end

  def seconds
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    yield
    Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
  end

  # Each charged call's role and how it ended, by role.
  def ended(run)
    charged = Giraffe::CallLedger.new(run).entries.values.select { |call| call.key?("charge") }
    charged.map { |call| call.values_at("role", "ended") }.sort_by(&:first)
  end

  def sleeping_command(pid_file)
    Giraffe::Command.new.capture(["/bin/sh", "-c", "echo $$ > #{pid_file}.new && mv #{pid_file}.new #{pid_file} && exec sleep 60"], cwd: tmp)
  end

  def await(path)
    200.times { File.exist?(path) ? break : sleep(0.02) }
    File.exist?(path)
  end
end
