# frozen_string_literal: true

require_relative "support/harness_fixture"

class HarnessJournalAndCliTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_load_recovers_state_from_the_journal
    run = start
    recovered = Giraffe::Run.load(run.path)
    assert_equal run.id, recovered.id
    assert_equal run.state, recovered.state
  end

  def test_cli_start_answer_and_resume_keep_script_position_and_human_answers
    source, script_file, ticket_file = read_source
    started = read_started(script_file: script_file, source: source, ticket_file: ticket_file)
    question, resumed = journal_and_cli_assert_question(started)
    assert_answer(resumed: resumed, started: started, question: question)
    assert_equal "waiting_for_answers", cli("graph", started["path"])["nodes"].find { |row| row["id"] == "INVESTIGATE" }["status"]
  end

  private def read_source
    source = {"triage" => [{"questions" => ["Which greeting?"]}, triage], "investigate" => [{"questions" => ["Where is the prior art?"]}]}
    script_file = File.join(tmp, "script.json")
    ticket_file = File.join(tmp, "ticket.json")
    [source, script_file, ticket_file]
  end

  private def read_started(script_file:, source:, ticket_file:)
    config_file = File.join(tmp, "giraffe.json")
    File.write(script_file, JSON.generate(source))
    File.write(ticket_file, JSON.generate(ticket))
    File.write(config_file, JSON.generate(config(**investigating).data.merge("script" => script_file)))
    started = cli("start", "--ticket-file", ticket_file, "--config", config_file)
  end

  private def journal_and_cli_assert_question(started)
    assert_equal "waiting_for_answers", started["status"]
    question = started["questions"].first["id"]
    cli("answer", started["path"], question, "Use fixed")
    resumed = cli("resume", started["path"])
    [question, resumed]
  end

  private def assert_answer(resumed:, started:, question:)
    assert_equal "waiting_for_answers", resumed["status"]
    assert_equal "investigate", resumed["questions"].first["role"]
    stored = Giraffe::Run.load(started["path"])
    assert_equal "Use fixed", stored.state["answers"][question]["answer"]
    assert_equal 2, stored.state.dig("runtime", "script_positions", "triage")
  end

  def test_cli_restore_installs_the_last_checkpoint_as_a_loadable_run
    run, restored = journal_and_cli_assert_synced
    journal_and_cli_assert_graph(run: run, restored: restored)
  end

  private def journal_and_cli_assert_synced
    run = start(store: "mirrored")
    assert run.sync["synced"]
    restored = cli("restore", run.id, "--context", "+test/runs", "--ticket", ticket["id"], "--destination", File.join(tmp, "restored"))
    assert_equal "restored", restored["status"]
    [run, restored]
  end

  private def journal_and_cli_assert_graph(run:, restored:)
    assert_equal run.state["revision"], restored["revision"]
    assert_equal run.id, cli("status", restored["path"]).dig("graph", "run_id")
  end
end

class HarnessCliCancelTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_cli_cancel_requests_an_active_run_and_marks_an_idle_one
    run = start
    active = run.lock { cli("cancel", run.path) }
    assert active["cancel_requested"]
    refute_equal "cancelled", active["status"], "the active harness stops itself"
    assert_equal "cancelled", cli("cancel", run.path)["status"]
  end

  def test_cli_dry_run_performs_no_run_model_temper_or_git_writes
    ticket_file, config_file = read_ticket_file
    head = cli_cancel_assert_head(ticket_file: ticket_file, config_file: config_file)
    assert_head_for_cli_dry_run_performs(head)
  end

  private def read_ticket_file
    ticket_file = File.join(tmp, "ticket.json")
    config_file = File.join(tmp, "giraffe.json")
    File.write(ticket_file, JSON.generate(ticket))
    File.write(config_file, JSON.generate(config(store: "mirrored").data))
    [ticket_file, config_file]
  end

  private def cli_cancel_assert_head(ticket_file:, config_file:)
    head = git.head(repo)
    output = cli("start", "--ticket-file", ticket_file, "--config", config_file, "--dry-run")
    assert_equal "dry_run", output["status"]
    refute File.exist?(File.join(tmp, "runs"))
    head
  end

  private def assert_head_for_cli_dry_run_performs(head)
    refute File.exist?(ENV["FAKE_TEMPER_LOG"])
    assert_equal head, git.head(repo)
  end
end

class HarnessWorkflowPinsTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  def test_run_started_under_an_older_spec_command_stays_readable
    [[], ["rspec"], ["rspec", "--line", "{line}"]].each do |older|
      assert_graph(older)
    end
  end

  private def assert_graph(older)
    run = start
    # A pre-workflow journal never had a workflow pin in its first record.
    legacy = run.state["config"].except("workflow_snapshot").merge("spec_command" => older)
    File.write(File.join(run.directory, "run.state.jsonl"), JSON.generate(run.state.merge("config" => legacy)) + "\n")
    assert_equal older, Giraffe::Run.load(run.path).config["spec_command"]
    assert_equal run.id, cli("status", run.path).dig("graph", "run_id")
  end

  def test_workflow_pin_cannot_be_removed_replaced_or_used_with_a_different_spec_command
    alternate = assert_alternate
    [config.data, alternate].each do |replacement|
      assert_replacement(replacement)
    end
  end

  private def assert_replacement(replacement)
    pinned = start
    pinned.update(config: replacement)
    error = assert_raises(Giraffe::Error) { Giraffe::Run.load(pinned.path) }
    assert_match(/workflow changed/, error.message)
    assert_raises(Giraffe::Error) { pinned.lock { flunk "unexpected writer" } }
  end

  private def assert_alternate
    run = start
    run.update(config: run.state["config"].merge("spec_command" => ["different", "{spec}"]))
    assert_raises(Giraffe::Workflows::Invalid) { Giraffe::Run.load(run.path) }

    alternate = config(workflow: {"finish" => "PLAN"}).pinned.data
  end
end
