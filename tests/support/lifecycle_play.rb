# frozen_string_literal: true

require "minitest/autorun"
require_relative "../../lib/giraffe/eval/lifecycle/chrome/desk"
require_relative "../../lib/giraffe/eval/lifecycle/forge"
require_relative "../../lib/giraffe/eval/lifecycle/readiness"
require_relative "../../lib/giraffe/eval/lifecycle/stage"

# Plays an arm by hand on one ticket: commits a scenario's files, opens the pull request through the trial's gh, and has the
# result graded.
module LifecyclePlay
  include Giraffe::Eval::Lifecycle

  private

  attr_reader :stage, :scenario, :forge

  # Yields once the clone and the simulated GitHub are there, and returns the grade of what the block left behind.
  def play(id, &play)
    @scenario = Scenario.select([id]).first
    Stage.open(scenario) do |stage|
      @stage = stage
      Chrome::Desk.new(stage.desk).serve { grade(&play) }
    end
  end

  def grade(&)
    checks = Examiner.checks(false, env: stage.env)
    @forge = Forge.new(scenario, stage: stage, checks: checks, pace: Forge::Pace.new(ci: 0, review: 0))
    forge.serve(&)
    Readiness.new(scenario, stage: stage, checks: checks).call
  end

  # Commits the files of one of the scenario's steps, and what the block writes, to the pull request's branch.
  def push(step, message: "Do it")
    stage.git("checkout", "-q", "-B", "ticket") unless stage.git("branch", "--show-current").strip == "ticket"
    FileUtils.cp_r("#{scenario.path(step)}/.", stage.repo)
    yield(stage.repo) if block_given?
    ["add -A", "commit -q -m #{message.tr(' ', '-')}", "push -q origin HEAD:ticket"].each { |line| stage.git(*line.split) }
    stage.git("rev-parse", "HEAD").strip
  end

  def gh(*args)
    Giraffe::Command.new.run!([File.join(stage.bin, "gh"), *args], cwd: stage.repo, env: stage.env)
  end

  def open_pull(title, body: "What the ticket asks for.")
    gh("pr", "create", "--title", title, "--body", body, "--head", "ticket", "--base", "main")
  end

  # Opens the pull request with one of the scenario's steps, and waits until the review bot has read it.
  def publish(step, title:)
    sha = push(step)
    open_pull(title)
    sleep(0.1) until forge.error || stage.state.read["reviews"].any? { |review| review["sha"] == sha }
  end

  # Replies to every comment of the review bot.
  def answer(text)
    stage.state.read["threads"].each do |thread|
      gh("api", "repos/example/corner-shop/pulls/7/comments/#{thread['comments'].first['id']}/replies", "-f", "body=#{text}")
    end
  end

  def broken(grade) = grade["gates"].reject { |_gate, problems| problems.empty? }.keys

  # A machine whose Claude Code is this shell script, for the trials that the block starts.
  def with_claude(script, &)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "claude"), "#!/bin/sh\n#{script}", perm: 0o755)
      with_first_on_path(dir, &)
    end
  end

  def with_first_on_path(dir)
    before = ENV.fetch("PATH")
    ENV["PATH"] = "#{dir}:#{before}"
    yield
  ensure
    ENV["PATH"] = before
  end
end
