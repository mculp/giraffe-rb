# frozen_string_literal: true

module ControlControllerFixture
  CLI = File.expand_path("../../bin/giraffe", __dir__)

  def setup
    prepare_paths
    initialize_repo
    write_run_inputs
  end

  private def prepare_paths
    @dir = Dir.mktmpdir("giraffe controller ")
    @repo = File.join(dir, "app")
    @root = File.join(dir, "runs")
    @script = File.join(dir, "script.json")
    prepare_input_paths
  end

  private def prepare_input_paths
    @config = File.join(dir, "config.json")
    @ticket = File.join(dir, "ticket.json")
  end

  private def initialize_repo
    Dir.mkdir(repo)
    git("init", "-b", "main")
    git("-c", "user.name=Test", "-c", "user.email=test@example.org", "-c", "core.hooksPath=/dev/null",
        "-c", "commit.gpgsign=false", "commit", "--allow-empty", "-m", "base")
    git("remote", "add", "origin", File.join(dir, "offline.git"))
  end

  private def write_run_inputs
    File.write(ticket, JSON.generate(id: "DEMO-17", title: "Change the greeting", description: "Private ticket body"))
    File.write(script, JSON.generate(triage: [{questions: ["Who is the audience?"]}, {questions: ["Which language?"]}]))
    @settings = {repo: repo, runs_dir: root, base: "main", store: "local", github_repo: "example/app",
                 runner: "scripted", script: script, checks: [["true"]], spec_command: ["ruby", "{spec}"]}
    File.write(config, JSON.generate(settings))
  end


  def teardown
    FileUtils.remove_entry(dir)
  end

  private def git(*args)
    text, status = Open3.capture2e("git", *args, chdir: repo)
    raise text unless status.success?
  end

  private def raw(*args)
    Open3.capture3(RbConfig.ruby, CLI, *args, chdir: dir)
  end

  private def cli(*args)
    out, err, status = raw(*args)
    assert status.success?, err
    JSON.parse(out)
  end

  private def rejected(*args)
    out, err, status = raw(*args)
    refute status.success?, out
    JSON.parse(err).fetch("error")
  end

  private def start_args
    ["start", "--config", config, "--ticket-file", ticket, "--background", "--request-id", "demo-start"]
  end

  # Wait for the writer to release its lease as well as for the final journal append.
  private def settled(path)
    Timeout.timeout(15) { wait_for_writer(path) }
  end

  private def wait_for_writer(path)
    loop do
      run = released_run(path)
      return run if run
      sleep 0.02
    end
  end

  private def released_run(path)
    run = Giraffe::Run.load(path)
    run.lock { run unless %w[queued running].include?(run.state["status"]) }
  rescue Giraffe::RunLocked
    nil
  end

  private

  attr_reader :config, :dir, :repo, :root, :script, :settings, :ticket

  private def start_for_sync
    database = File.join(dir, "runs.sqlite3")
    File.write(config, JSON.generate(settings.merge(store: "mirrored", backend: "sqlite", database: database)))
    run = Giraffe::Run.start(Giraffe::Config.load(config), ticket: JSON.parse(File.read(ticket)))
    [database, run]
  end
end
