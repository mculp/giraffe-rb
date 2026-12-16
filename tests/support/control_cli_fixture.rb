# frozen_string_literal: true

module ControlCliFixture
  CLI = File.expand_path("../../bin/giraffe", __dir__)

  def setup
    prepare_paths
    initialize_repo
    write_run_inputs
  end

  private def prepare_paths
    @dir = Dir.mktmpdir("giraffe control ")
    @root = File.join(dir, "runs")
    @repo = File.join(dir, "app")
    @path = File.join(dir, "config.json")
    @script = File.join(dir, "script.json")
  end

  private def initialize_repo
    Dir.mkdir(repo)
    git("init", "-b", "main")
    git("remote", "add", "origin", File.join(dir, "offline.git"))
    advance_base
  end

  private def write_run_inputs
    @config = initial_config
    File.write(path, JSON.generate(config))
    @ticket = {"id" => "DEMO-1", "title" => "A greeting", "description" => "Private details"}
    File.write(script, JSON.generate(triage: [{questions: ["Who?", "Where?"]}, {questions: ["Which date?"]}]))
  end

  private def initial_config
    {"repo" => repo, "github_repo" => "example/app", "base" => "main", "runner" => "scripted",
               "script" => script, "store" => "local", "runs_dir" => root, "spec_command" => ["ruby", "{spec}"],
               "checks" => [["true"]]}
  end


  def teardown = FileUtils.remove_entry(dir)

  private def git(*args)
    out, process = Open3.capture2e("git", *args, chdir: repo)
    raise out unless process.success?
    out.strip
  end

  private def advance_base
    git("-c", "user.name=Test", "-c", "user.email=test@example.org", "-c", "core.hooksPath=/dev/null",
        "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "base")
  end

  private def control(**fields)
    out, err, process = Open3.capture3(RbConfig.ruby, CLI, "control", "--config", path, stdin_data: JSON.generate(fields), chdir: dir)
    return JSON.parse(out) if process.success?
    error = JSON.parse(err)
    raise Giraffe::Error, error.fetch("code", nil) || error.fetch("error")
  end

  private def rejected(pattern, **fields)
    assert_match pattern, assert_raises(Giraffe::Error) { control(**fields) }.message
  end

  private def review = control(action: "review", ticket: ticket)
  private def launch(plan: review) = {action: "start", ticket: ticket, fingerprint: plan["fingerprint"], request_id: plan["request_id"]}
  private def change(run, action:) = {action: action, id: run.fetch("run_id"), revision: run.fetch("revision"), request_id: SecureRandom.uuid}

  private def settled(id)
    Timeout.timeout(15) { wait_for_run(id) }
  end

  private def wait_for_run(id)
    loop do
      row = control(action: "observe", id: id)["run"]
      return row if row["actions"].include?("answer") || row["status"] == "paused"
      sleep 0.04
    end
  end

  private def start_mirrored_run
    File.write(path, JSON.generate(config.merge("store" => "mirrored", "backend" => "sqlite")))
    id = control(**launch)["run_id"]
    row = settled(id)
    [id, row]
  end

  private

  attr_reader :config, :dir, :path, :repo, :root, :script, :ticket
end
