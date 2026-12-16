# frozen_string_literal: true

module ControlAnswerCliFixture
  CLI = File.expand_path("../../bin/giraffe", __dir__)

  def setup
    prepare_paths
    initialize_repo
    write_start_inputs
  end

  private def prepare_paths
    @dir = Dir.mktmpdir("giraffe answer ")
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

  private def write_start_inputs
    File.write(ticket, JSON.generate(id: "DEMO-82", title: "Clarify questions", description: "Need multiple answers"))
    File.write(script, JSON.generate(triage: [{questions: ["Who is the audience?", "Which language?", "Which tone?"]},
                                               {questions: ["Ready to proceed?"]}]))
    write_config
  end

  private def write_config
    File.write(config, JSON.generate(repo: repo, runs_dir: root, base: "main", store: "local",
                                      github_repo: "example/app", runner: "scripted", script: script,
                                      checks: [["true"]], spec_command: ["ruby", "{spec}"]))
  end


  def teardown
    FileUtils.remove_entry(dir)
  end

  private def git(*args)
    text, status = Open3.capture2e("git", *args, chdir: repo)
    raise text unless status.success?
  end

  private def raw(*args, stdin: nil)
    Open3.capture3(RbConfig.ruby, CLI, *args, chdir: dir, stdin_data: stdin)
  end

  private def cli(*args, stdin: nil)
    out, err, status = raw(*args, stdin: stdin)
    assert status.success?, err
    [JSON.parse(out), out]
  end

  private def rejected(*args, stdin: nil)
    out, err, status = raw(*args, stdin: stdin)
    refute status.success?, out
    JSON.parse(err).fetch("error")
  end

  private def start_run
    parsed, = cli("start", "--config", config, "--ticket-file", ticket)
    Giraffe::Run.load(parsed.fetch("path"))
  end

  private

  attr_reader :config, :dir, :repo, :root, :script, :ticket
end
