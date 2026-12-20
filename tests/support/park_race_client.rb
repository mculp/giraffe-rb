# frozen_string_literal: true

require "open3"
require "securerandom"

# An external client of a parked run: it observes through `giraffe control` and answers at the revision it saw.
module ParkRaceClient
  CLI = File.expand_path("../../bin/giraffe", __dir__)

  def observe(run) = control(run: run, action: "observe", id: run.id).fetch("run")

  def assert_same_revision_twice(run)
    first, second = Array.new(2) { observe(run)["revision"] }
    assert_equal first, second
    assert_equal run.state["revision"], first
  end

  def assert_answer_accepted(run)
    observed = observe(run)
    control(run: run, **answer_request(run: run, observed: observed, revision: observed["revision"]))
    assert_empty observe(run)["questions"]
  end

  def answer_error(run, revision:)
    observed = observe(run)
    assert_raises(Giraffe::Error) { control(run: run, **answer_request(run: run, observed: observed, revision: revision)) }.message
  end

  def answer_request(run:, observed:, revision:)
    {action: "answer", id: run.id, revision: revision, request_id: SecureRandom.uuid,
     question_id: observed["questions"].first.fetch("id"), answer: "Hello"}
  end

  # The control CLI refuses a run whose pinned config differs from the one it is given.
  def config_file(run)
    File.join(tmp, "control.json").tap { |path| File.write(path, JSON.generate(run.state.fetch("config").except("workflow_snapshot"))) }
  end

  def control(run:, **fields)
    out, err, process = Open3.capture3(RbConfig.ruby, CLI, "control", "--config", config_file(run), stdin_data: JSON.generate(fields), chdir: tmp)
    return JSON.parse(out) if process.success?
    error = JSON.parse(err)
    raise Giraffe::Error, error.fetch("code", nil) || error.fetch("error")
  end
end
