# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "securerandom"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/observer"
require_relative "../lib/giraffe/build_interruptions"

class BuildInterruptionRecoveryUiTest < Minitest::Test
  def setup
    prepare_repo
    @config = run_config
    @fixture_run = Giraffe::Run.start(config.pinned, ticket: {"id" => "GIR-102", "title" => "Dirty worktree recovery", "description" => "Recover edits."})
  end

  private def run_config
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => repo, "runs_dir" => File.join(tmp, "runs"),
      "github_repo" => "example/app", "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"],
      "max_turns" => 30))
  end

  private def prepare_repo
    @tmp = Dir.mktmpdir("giraffe-recovery-ui-")
    @repo = File.join(tmp, "app")
    Dir.mkdir(repo)
  end

  def teardown = FileUtils.remove_entry(tmp)

  def test_observer_projects_open_build_interruption_and_omits_it_once_resolved
    observer = Giraffe::Observer.new(config["runs_dir"])
    assert_nil observer.read(fixture_run.id).dig("run", "build_interruption")

    log = open_interruption

    assert_open_interruption(observer)

    resolve_interruption(log: log, observer: observer)
  end

  private def assert_open_interruption(observer)
    info = observer.read(fixture_run.id).dig("run", "build_interruption")
    assert_visible_changes(info)
    assert_turn_budget(info)
  end

  private def open_interruption
    log = Giraffe::BuildInterruptions.new(fixture_run)
    log.open!("build:a1:u1", head: "a" * 40, reason: "max_turns",
              edits: {"modified" => ["lib/app.rb"], "untracked" => ["tests/app_test.rb"]})
    log.grant_turns!("build:a1:u1", amount: 10, resume: 2)
    log
  end

  private def assert_visible_changes(info)
    assert info
    assert_equal true, info["has_max_turns"]
    assert_equal ["lib/app.rb"], info["modified"]
    assert_equal ["tests/app_test.rb"], info["untracked"]
  end

  private def assert_turn_budget(info)
    assert_equal 40, info["current_turns"]
    assert_equal 200, info["max_turns"]
    assert_equal 160, info["remaining_turns"]
    assert_equal 1, info["units"].size
  end

  private def resolve_interruption(log:, observer:)
    log.resolve!("build:a1:u1", action: "kept", resume: 3)
    assert_nil observer.read(fixture_run.id).dig("run", "build_interruption")
  end

  def test_control_run_input_validates_resume_recovery_options
    base = {"action" => "resume", "id" => fixture_run.id, "revision" => 1, "request_id" => SecureRandom.uuid}
    Giraffe::Control::RunInput.check!(base.merge("keep_edits" => true), commands: Giraffe::Control::RunCommands::COMMANDS)
    Giraffe::Control::RunInput.check!(base.merge("discard_edits" => true, "extra_turns" => 25), commands: Giraffe::Control::RunCommands::COMMANDS)

    invalid_fields.each { |fields| assert_refused(base.merge(fields)) }
  end

  private def assert_refused(bad)
    assert_raises(Giraffe::Control::Refusal, bad.inspect) do
      Giraffe::Control::RunInput.check!(bad, commands: Giraffe::Control::RunCommands::COMMANDS)
    end
  end

  INVALID_FIELDS = [
      {"keep_edits" => true, "discard_edits" => true},
      {"keep_edits" => "yes"},
      {"extra_turns" => 0},
      {"extra_turns" => 201},
      {"extra_turns" => "10"},
      {"action" => "cancel", "discard_edits" => true},
      {"action" => "sync", "extra_turns" => 5},].freeze

  private def invalid_fields = INVALID_FIELDS

  private

  attr_reader :config, :repo, :fixture_run, :tmp
end
