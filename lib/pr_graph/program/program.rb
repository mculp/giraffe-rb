# frozen_string_literal: true

require_relative "../logs/event_log"
require_relative "plan"
require_relative "journal"
require_relative "state"
require_relative "scheduler"
require_relative "launch"

module PrGraph
  # A program schedules child runs from the plan, recorded launches, child journals, and live PRs.
  class Program
    class ProgramError < ContractError; end

    PLAN_FIELDS = %w[program_id repo github_repo base max_building max_open env_offset context launch tickets].freeze
    TICKET_FIELDS = %w[id branch blocked_by status reason].freeze
    LAUNCH_GRACE = 20 * 60
    STALL_AFTER = 3 * 60 * 60
    OPEN = %w[launching building published stalled].freeze
    WATCHED = %w[state launch question answer supervisor].freeze
    DEFAULT_LAUNCHER = ->(command) { system(command) || raise(ProgramError, "launch failed: #{command}") }
    InitialPlan = Data.define(:directory, :plan)

    attr_reader :plan

    def self.validate_plan!(plan) = Programs::Plan.validate!(plan)
    def self.check_acyclic!(tickets) = Programs::DependencyGraph.new(tickets).check!
    def self.describe(event) = Programs::EventDescription.describe(event)

    def self.init(*input)
      initial = InitialPlan.new(*input)
      Programs::Plan.write(initial.plan, directory: initial.directory)
    end

    DEFAULT_PR_ADAPTER = ->(repo, number) { Programs::GitHubPr.new.call(repo, number: number) }

    def initialize(dir:, runs_dir:, pr_adapter: DEFAULT_PR_ADAPTER, now: -> { Time.now.utc })
      @plan = Programs::Plan.validate!(JSON.parse(File.read(File.join(dir, "plan.json"))))
      @journal = Programs::Journal.new(dir, now: now)
      @questions = Programs::Questions.new(journal, default_supervisor: plan["supervisor"])
      @scheduler = build_scheduler(runs_dir, pr_adapter: pr_adapter, now: now)
      @launch = Programs::Launch.new(dir, plan: plan, journal: journal, now: now)
    end

    def tickets = plan.fetch("tickets")
    def states = scheduler.states
    def actions = scheduler.actions
    def supervisor = questions.supervisor
    def supervise(session) = questions.supervise(session)
    def ask(*details)
      request = Programs::Questions::Question.new(*details)
      raise ProgramError, "#{request.ticket} is not in the plan" unless tickets.any? { |ticket| ticket["id"] == request.ticket }
      questions.ask(request)
    end
    def answer(*details) = questions.answer(Programs::Questions::Answer.new(*details))
    def answer_for(question_id) = questions.answer_for(question_id)
    def open_questions = questions.open
    def events_after(offset) = journal.after(offset)

    def tick(runner: DEFAULT_LAUNCHER)
      journal.record_states(states)
      planned = actions
      planned.each { |action| launch.call(action, runner: runner) }
      planned
    end

    def reopen(id, reason:, runner: DEFAULT_LAUNCHER)
      action = scheduler.reopen(id, reason: reason)
      launch.call(action, runner: runner)
      action
    end

    def status
      tickets.map do |ticket|
        state = states.fetch(ticket["id"])
        [ticket["id"], *state.values_at("state", "pr", "base_ref", "detail")].map(&:to_s)
      end
    end

    private

    attr_reader :journal, :questions, :scheduler, :launch

    def build_scheduler(runs_dir, pr_adapter:, now:)
      sources = Programs::State::Sources.new(journal, questions, Programs::ChildRuns.new(runs_dir), pr_adapter)
      state = Programs::State.new(plan, sources: sources, now: now)
      Programs::Scheduler.new(plan, state: state, now: now, journal: journal)
    end
  end
end
