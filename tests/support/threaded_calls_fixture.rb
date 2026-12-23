# frozen_string_literal: true

# Model calls whose runner answers on whichever thread asks, after a delay each test chooses.
module ThreadedCallsFixture
  SPEC_AUDIT = {"questions" => [], "specs" => []}.freeze

  class ThreadedRunner
    attr_reader :tasks

    def initialize(concurrent: true, **entries)
      @concurrent, @entries, @tasks = concurrent, entries, Queue.new
    end

    def concurrent? = concurrent
    def model_for(_task) = "stub"

    def call(task)
      tasks << task
      {"output" => entries.fetch(task.step.to_sym).call(task), "usage" => {"cost_usd" => 0.25, "turns" => 1}}
    end

    def limits = Array.new(tasks.size) { tasks.pop }.to_h { |task| [task.step, task.budget_usd] }

    private

    attr_reader :concurrent, :entries
  end

  private

  def audits(review: 0.25, spec_audit: 0.25, concurrent: true)
    ThreadedRunner.new(concurrent: concurrent, review: slow(CoreModelRunnerFixture::REVIEW, delay: review), spec_audit: slow(SPEC_AUDIT, delay: spec_audit))
  end

  def slow(output, delay: 0.25) = ->(_task) { sleep(delay) && output }
  def model(run, runner:) = Giraffe::Model.new(run, runner: runner, git: CoreModelRunnerFixture::StillGit.new)
  def both(model) = model.alongside(asked("spec_audit")) { [model.call(asked("review")), model.call(asked("spec_audit"))] }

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
