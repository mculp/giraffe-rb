# frozen_string_literal: true

module ControlVerifyFixture
  SPEC = "test/greeting_test.rb"
  LINT = [[RbConfig.ruby, "-e", "exit 0"]].freeze

  def setup
    prepare_checkout
    commit_base
    initialize_origin
    configure_temper
    @github = VerifyShortCircuit::FakeGitHub.new
  end

  private def prepare_checkout
    @tmp = Dir.mktmpdir("giraffe-verify-short-circuit-")
    @repo = File.join(tmp, "app")
    @git = Giraffe::Git.new
    @command = Giraffe::Command.new
    Dir.mkdir(repo)
  end

  private def commit_base
    git.call(repo, "init", "-b", "main")
    git.call(repo, "config", "user.name", "Giraffe Test")
    git.call(repo, "config", "user.email", "giraffe@example.test")
    File.write(File.join(repo, "app.rb"), "puts 'base'\n")
    git.commit(repo, message: "base")
  end

  private def initialize_origin
    @origin = File.join(tmp, "origin.git")
    command.run!(["git", "init", "--bare", origin], cwd: tmp)
    git.call(repo, "remote", "add", "origin", origin)
    git.call(repo, "push", "-u", "origin", "main")
  end

  private def configure_temper
    @old_env = ENV.to_h
    ENV["FAKE_TEMPER_CONTEXT"] = File.join(tmp, "temper.json")
    ENV["FAKE_TEMPER_LOG"] = File.join(tmp, "temper.log")
    ENV["PR_GRAPH_TEMPER_BIN"] = File.join(VerifyShortCircuit::ROOT, "evals/fixtures/fake_temper.rb")
    File.write(ENV["FAKE_TEMPER_CONTEXT"], JSON.generate("context" => "+test/runs", "rows" => [], "contents" => {}, "artifacts" => [], "shapes" => {}))
  end


  def teardown
    ENV.replace(old_env)
    FileUtils.remove_entry(tmp)
  end

  private def config(**overrides)
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => repo, "runs_dir" => File.join(tmp, "runs"),
      "github_repo" => "example/app", "base" => "origin/main", "sandbox_checks" => false,
      "checks" => [[RbConfig.ruby, "-e", "abort 'wrong greeting' unless File.read('app.rb').include?('fixed')"]],
      "spec_command" => [RbConfig.ruby, "{spec}"], "runner" => "scripted", "context" => "+test/runs").merge(overrides.transform_keys(&:to_s)))
  end

  private def start(**overrides) = Giraffe::Run.start(config(**overrides), ticket: ticket)

  private def counting_checks(run) = VerifyShortCircuit::CountingChecks.new(Giraffe::Checks.new(run.config, command: command))

  private def execute(run, data:, checks:)
    @runner = data.is_a?(Giraffe::Runners::Scripted) ? data : Giraffe::Runners::Scripted.new(data)
    Giraffe::Harness.new(run, runner: runner, github: github, checks: checks).run
  end

  private def verification_of(run)
    record = run.coordinator.snapshot["artifacts"].find { |row| row["family"] == "verification" && row["status"] == "current" }
    JSON.parse(File.read(File.join(run.directory, record["content_ref"])))
  end

  private def assert_nothing_beyond_the_checks_ran(checks, run:)
    assert_empty calls_to("spec_audit"), "no spec audit is paid for on a candidate that is already red"
    assert_empty checks.runs.select { |commands| commands.include?([RbConfig.ruby, SPEC]) }, "and no mutation proof runs the spec"
    assert_empty github.calls
    assert_includes calls_to("build").last[:prompt], verification_of(run)["reason"]
  end

  private def red_run(audit_output, **overrides)
    data = scripted_audit(audit_output)
    run = start(**overrides)
    checks = counting_checks(run)
    execute(run, data: data, checks: checks)
    [run, checks]
  end

  private def scripted_audit(audit_output)
    data = script(writes_a_spec: true)
    data["audit"] = [audit_output]
    data
  end

  include ControlVerifyResponses

  private

  attr_reader :command, :git, :github, :old_env, :origin, :repo, :runner, :tmp
end
