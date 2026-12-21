# frozen_string_literal: true

require "json"
require "minitest/mock"
require_relative "project_presets_helpers"
require_relative "../../lib/giraffe/project/stack_pr_client"

# Fixtures for Project Stack retarget tests: a delivered three-PR stack, recorded publications, and a fake PR client.
module ProjectStackRetargetHelpers
  include ProjectPresetsHelpers

  PUBS = {}

  Stack = Struct.new(:project, :runs) do
    def branch(number) = "giraffe/#{runs[number - 1]}"
  end

  FakePublication = Struct.new(:pub) do
    def recorded_view(**) = {"publication" => pub}
  end

  # Records view and edit_base calls and keeps PR state in memory.
  class FakeClient
    attr_reader :views, :edits, :prs
    attr_accessor :failing

    def initialize(prs)
      @prs, @views, @edits, @failing = prs, [], [], []
    end

    def view(*call)
      views << call
      prs.fetch(call.last).dup
    end

    def edit_base(*call, base:)
      raise Giraffe::Error, "gh failed token ghp_#{'a' * 36}" if failing.include?(call.last)
      edits << [*call, base]
      prs.fetch(call.last)["baseRefName"] = base
    end

    def merge!(number) = prs.fetch(number)["state"] = "MERGED"
  end

  # Captures every command a StackPrClient hands to the transport.
  class FakeRunner
    def commands = @commands ||= []

    def capture(*command)
      commands << command
      '{"state":"OPEN"}'
    end
  end

  private

  def fake(prs) = FakeClient.new(prs)

  def open_pr(base) = {"state" => "OPEN", "baseRefName" => base, "headRefOid" => "x"}

  def merged_pr(base) = {"state" => "MERGED", "baseRefName" => base, "headRefOid" => "x"}

  def closed_pr(base) = {"state" => "CLOSED", "baseRefName" => base, "headRefOid" => "x"}

  def moves(out) = out["retargeted"].map { |move| move.values_at("pr", "from", "to") }

  def publish(run_id, number:, base:) = PUBS[run_id] = {"number" => number, "repository" => "example/app", "base_ref" => base}

  def advance(project) = Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick

  def tick(project, client:)
    with_publications { Giraffe::Project::Driver.new(project.reload!, launcher: spawner, pr_client: client).tick }
  end

  def with_publications(&)
    original = Giraffe::Run.method(:load)
    Giraffe::Run.stub(:load, ->(path) { with_recorded_publication(original.call(path)) }, &)
  end

  def with_recorded_publication(run)
    pub = PUBS[run.id]
    run.define_singleton_method(:coordinator) { FakePublication.new(pub) } if pub
    run
  end

  # Launches and delivers ISS-1..3 as a stack, then records one publication per child run.
  def delivered_stack
    PUBS.clear
    _config, project = start_project("giraffe-project-stack")
    3.times { |i| advance(project) && deliver_branch!(child_run(spawned[i].last)) }
    advance(project)
    published(Stack.new(project, spawned.map(&:last)))
  end

  def published(stack)
    stack.runs.each_with_index { |run, i| publish(run, number: i + 1, base: i.zero? ? "main" : stack.branch(i)) }
    stack
  end

  def rebase(run_id, onto:)
    child = child_run(run_id)
    child.update(config: child.state["config"].merge("pr_base" => onto))
  end
end
