# frozen_string_literal: true

module CoreModelRunnerFixture
  private attr_reader :tmp

  ROOT = File.expand_path("../..", __dir__)
  REVIEW = {"questions" => [], "summary" => "Looks fine", "findings" => []}.freeze
  DONE = {"questions" => [], "summary" => "Done"}.freeze

  # A checkout that never moves, so a call is judged only by what it was asked and what came back.
  class StillGit
    def head(_cwd) = "0123abc"
    def fingerprint(_cwd) = {"head" => "0123abc"}
    def writer_state(_cwd) = {"head" => "0123abc"}
    def unchanged!(_cwd, before:) = nil
  end

  class FakeCommand
    private attr_reader :output

    attr_reader :requests
    def initialize(output) = (@output, @requests = output, [])
    def run!(*, **) = "2.1.312 (Claude Code)"
    def capture(argv, **options)
      requests << [argv, options]
      {"status" => 0, "stdout" => JSON.generate("type" => "result", "subtype" => "success", "is_error" => false, "total_cost_usd" => 0.5, "num_turns" => 3,
                                                "structured_output" => {"output" => output}), "stderr" => ""}
    end
  end

  def setup = @tmp = Dir.mktmpdir("giraffe-model-runner-test-")
  def teardown = FileUtils.remove_entry(tmp)

  private

  def start(**overrides)
    Giraffe::Run.start(Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => tmp, "runs_dir" => File.join(tmp, "runs"), "context" => "+test/runs", "github_repo" => "example/app",
      "checks" => [[RbConfig.ruby, "-e", "1"]], "spec_command" => [RbConfig.ruby, "{spec}"], "runner" => "scripted").merge(overrides.transform_keys(&:to_s))),
                       ticket: {"id" => "DEMO-1", "title" => "Show a greeting", "description" => "Say hello."})
  end

  def asked(role, unit: "main", writable: false, inputs: {"files" => ["app.rb"]})
    Giraffe::Model::Request.new(role: role, attempt: "attempt-1", unit: unit, inputs: inputs, cwd: tmp, writable: writable)
  end

  def role_schema(role) = JSON.parse(File.read(File.join(ROOT, "schemas", "#{role}.json")))
  def prompt_for(role, inputs:) = File.read(File.join(ROOT, "prompts", "#{role}.md")) + "\n\n" + JSON.generate("preferences_and_skills" => [], "inputs" => inputs, "human_answers" => {})
end
