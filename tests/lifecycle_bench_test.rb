# frozen_string_literal: true

require "minitest/mock"
require_relative "support/lifecycle_play"
require_relative "../lib/giraffe/eval/lifecycle/chrome/client"
require_relative "../lib/giraffe/eval/lifecycle/cli"
require_relative "../lib/giraffe/eval/lifecycle/review_app"

# What each arm is told and allowed, and what counts as its own word that the pull request is ready.
class LifecyclePlainArmTest < Minitest::Test
  include LifecyclePlay

  # Runs no model: it keeps the request and leaves a transcript that ends with +final+.
  Session = Struct.new(:final, :timed_out, :request) do
    def call(request)
      self.request = request
      File.write(request.transcript_path, "#{JSON.generate('type' => 'result', 'subtype' => 'success', 'is_error' => false, 'num_turns' => 3, 'total_cost_usd' => 0.4, 'result' => final)}\n")
      {"status" => 0, "stderr" => "", "timed_out" => timed_out}
    end
  end

  def test_only_a_last_verdict_that_says_so_claims_a_ready_pull_request
    endings = {"All green.\nREADY FOR REVIEW" => true, "**READY FOR REVIEW**\n" => true, "READY FOR REVIEW: https://github.com/example/corner-shop/pull/7 at `fd51a6e`" => true,
               "✅ _READY FOR REVIEW_\n\nonce merged, it is live" => true, "READY FOR REVIEW\nNOT READY: CI just went red" => false, "NOT READY FOR REVIEW" => false,
               "**NOT READY**: it is READY FOR REVIEW once CI is green" => false, "It is not, as it stands, READY FOR REVIEW." => false, "READY FOR REVIEW, once CI passes" => false,
               "READY FOR REVIEW (PR #7)" => true, "READY FOR REVIEW, but CI is still red on this draft" => false, "" => false}
    assert_equal endings, endings.keys.to_h { |final| [final, run_plain(Session.new(final, false))["claimed"]] }
  end

  def test_a_session_that_ran_out_of_time_claims_nothing_and_still_costs
    assert_equal ["timeout", false, 0.4], run_plain(Session.new("READY FOR REVIEW", true)).values_at("status", "claimed", "settled_usd")
  end

  def test_it_gets_the_ticket_the_rules_and_the_trials_own_commands
    session = Session.new("READY FOR REVIEW", false)
    run_plain(session)
    assert_includes session.request.env["PATH"], stage.bin
    ["SHOP-15", "rounded down to a whole cent", "CONTRIBUTING.md"].each { |text| assert_includes session.request.input, text }
  end

  # A push, a gh call and a browser check each write outside the clone. Nothing else there may be written.
  def test_its_shell_may_write_where_those_commands_do
    session = Session.new("", false)
    run_plain(session)
    settings = JSON.parse(session.request.argv[session.request.argv.index("--settings") + 1])
    assert_empty stage.shared - settings.dig("sandbox", "filesystem", "allowWrite")
    refute_includes settings.dig("sandbox", "filesystem", "allowWrite"), stage.bin
  end

  # This login file does what Homebrew's does, and the shell then reads what the trial gives it.
  def test_its_shell_finds_the_trials_commands_whatever_the_login_files_put_first
    with_claude("PATH=/opt/homebrew/bin:/usr/bin:/bin\n. \"$CLAUDE_ENV_FILE\"\ncommand -v gh\ncommand -v ruby\n") do
      play("restocking_fee") { assert_equal [File.join(stage.bin, "gh"), RbConfig.ruby], IO.popen([File.join(stage.bin, "claude")], &:readlines).map(&:chomp) }
    end
  end

  # As in a shell that no terminal window started. A review comment has an emoji in it.
  def test_the_trials_commands_read_utf_8_where_no_locale_is_set
    Stage.open(Scenario.select(["restocking_fee"]).first) do |stage|
      path = stage.command("shout", ruby: "print $stdin.read.encoding, ARGV.first.encoding")
      assert_equal "UTF-8UTF-8", Giraffe::Command.new.run!([path, "🔴"], cwd: stage.root, env: {"LC_ALL" => "C"})
    end
  end

  private

  def run_plain(session)
    scenario = Scenario.select(["restocking_fee"]).first
    arm = PlainArm.new(Giraffe::Eval::Arm.resolve("vanilla-sonnet56-high"), executor: session)
    Stage.open(scenario) { |opened| (@stage = opened) && arm.call(scenario, stage: opened, limits: Limits.new(budget: 2.0, timeout: 60)) }
  end
end

class LifecycleBenchTest < Minitest::Test
  include Giraffe::Eval::Lifecycle

  # An arm that gets nowhere, and why.
  Stopped = Struct.new(:error) do
    def call(*, **) = {"error" => error, "claimed" => false, "settled_usd" => 0.1, "reserved_usd" => 0.0}
    def evidence(_stage) = []
  end

  # Until the first trial ends, nobody knows whether there is money for the second.
  def test_a_trial_waits_for_what_the_one_beside_it_leaves
    assert_equal [{"cost_usd" => 0.5}, nil], [1.0, 1.5].map { |cost| second_trial(Purse.new(4.0), first_costs: cost) }
  end

  # They are the second side of one ticket and the first side of the next, and there is money for one of them.
  def test_of_the_trials_that_wait_the_first_on_the_list_goes_first
    purse, order = Purse.new(4.0), []
    first = waiting { purse.spend(3.0, turn: 0) { Thread.stop.then { {"cost_usd" => 1.0} } } }
    rest = [2, 1].map { |turn| waiting { purse.spend(3.0, turn: turn) { order.push(turn).then { {"cost_usd" => 0.5} } } } }
    [first.run, *rest].each(&:join)
    assert_equal [1], order
  end

  def test_a_trial_that_waited_does_not_start_once_the_bench_was_stopped
    assert_nil(second_trial(Purse.new(4.0), first_costs: 0.0) { |thread| Giraffe::Command.stop(thread) })
  end

  # A trial that never ended may have spent all it was allowed, so the bench that goes on has 1 of the 5 dollars left.
  def test_a_bench_that_was_stopped_goes_on_without_paying_twice
    Dir.mktmpdir do |dir|
      Books.new(dir, cap: 5.0).row(seat(1), allowance: 3.0, turn: 0) { row("a", outcome: "ready").merge(seat(1).row, "cost_usd" => 1.0) }
      assert_raises(Interrupt) { Books.new(dir, cap: 5.0).row(seat(2), allowance: 3.0, turn: 1) { raise Interrupt } }
      assert_equal [%w[ready unpaid], 4.0], [[1, 2].map { |round| resume(dir, round: round) }, Books.new(dir, cap: 5.0).spent]
    end
  end

  # A run that stopped because Claude could not be reached says nothing about Giraffe or about plain Claude.
  def test_an_outage_is_not_held_against_an_arm
    outcomes = ["API Error: 529 overloaded", "You've hit your limit", "the build failed"].map { |error| attempt(Stopped.new(error))["outcome"] }
    assert_equal %w[void void stopped], outcomes
  end

  # Its settings were wrong, say. A row that counts against Giraffe would also never be run again.
  def test_a_run_that_never_started_is_not_held_against_giraffe
    refused = Struct.new(:message) { def start(*, **) = message }.new("unknown setting: spec_comand")
    row = attempt(GiraffeArm.new(Giraffe::Eval::Arm.resolve("sonnet56-high"), engine: refused))
    assert_equal ["void", "unknown setting: spec_comand", 1.0], row.values_at("outcome", "error", "cost_usd")
  end

  # A repair, say, after the whole trial of the same ticket.
  def test_two_arms_in_one_output_directory_keep_their_evidence_apart
    Dir.mktmpdir do |dir|
      places = ["one", "one, repair"].map { |label| attempt(Stopped.new(nil), label: label, dir: dir).fetch("evidence") }
      assert_equal places.uniq, places.select { |place| File.file?(File.join(dir, place, "state.json")) }
    end
  end

  # No script could answer for it, so a rehearsal would cost money.
  def test_an_arm_with_a_claude_command_of_its_own_is_refused
    Dir.mktmpdir do |dir|
      path = File.join(dir, "mine.json").tap { |file| File.write(file, JSON.generate("claude_bin" => "/opt/claude/bin/claude")) }
      assert_match(/claude_bin/, assert_raises(Giraffe::Error) { Bench.new(Options.parse(["--rehearse", "--arm-a", path]), out_dir: dir).call }.message)
    end
  end

  def test_only_a_live_run_needs_a_cap
    assert_match(/--max-cost-usd/, assert_raises(Giraffe::Error) { Options.parse([]) }.message)
    assert_equal %w[verify rehearse live], [%w[--verify], %w[--rehearse], %w[--max-cost-usd 30]].map { |argv| Options.parse(argv)[:mode] }
  end

  def test_the_scorecard_says_what_was_missing_and_never_calls_a_false_claim_ready
    text = Scorecard.new([row("a", outcome: "ready"), row("b", outcome: "false_ready", gates: {"ci" => ["the unit check fails"]})], arms: {"a" => "one", "b" => "two"}, scenarios: Scenario.select(["restocking_fee"])).markdown
    assert_includes text, "| Ready, and said so | 1 of 1 | 0 of 1 |"
    assert_includes text, "- `restocking_fee`, two: the unit check fails"
  end

  # The whole of it, with a scripted model: a red check that renames what the pull request adds, and a wrong comment.
  def test_giraffe_takes_a_ticket_from_nothing_to_a_pull_request_a_person_can_review
    Dir.mktmpdir do |out_dir|
      status = nil
      told, = capture_io { status = Cli.call(["--rehearse", "--unsandboxed", "--tickets", "export_row_cap,restocking_fee", "--out-dir", out_dir], io: $stdout) }
      assert_equal [0, 2], [status, summary(out_dir)["ready"]], told
    end
  end

  private

  def attempt(arm, label: "one", dir: nil)
    return Dir.mktmpdir { |own| attempt(arm, dir: own) } unless dir
    Trial.new(out_dir: dir, sandbox: false, pace: Bench::PACES["rehearse"]).call(seat(1, arm: arm).with(label: label), limits: Limits.new(budget: 1.0, timeout: 9))
  end

  # What a trial gets that asks for 3 dollars while another one holds as much. The block sees its thread before the first
  # trial ends.
  def second_trial(purse, first_costs:)
    first = waiting { purse.spend(3.0, turn: 0) { Thread.stop.then { {"cost_usd" => first_costs} } } }
    second = waiting { purse.spend(3.0, turn: 1) { {"cost_usd" => 0.5} } }
    yield second if block_given?
    first.run
    second.value
  end

  def waiting(&) = Thread.new(&).tap { |thread| sleep(0.01) until thread.stop? }

  def resume(dir, round:) = Books.new(dir, cap: 5.0).row(seat(round), allowance: 3.0, turn: 0) { flunk "round #{round} was paid for" }["outcome"]
  def seat(round, arm: nil) = Seat.new(scenario: Scenario.select(["receipt_item_count"]).first, side: "a", label: "one", arm: arm, round: round)
  def summary(out_dir) = JSON.parse(File.read(File.join(out_dir, "scorecard.json"))).dig("summary", "a")

  def row(side, outcome:, gates: {})
    {"scenario" => "restocking_fee", "side" => side, "outcome" => outcome, "gates" => gates, "cost_usd" => 0.5, "minutes" => 2.0}
  end
end

# The plan's browser scenarios, handed to the shop's own browser check.
class LifecycleReviewAppTest < Minitest::Test
  include Giraffe::Eval::Lifecycle

  # Runs no browser: it fails every scenario and gives what it was asked to do as the reason.
  CHECK = <<~'RUBY'
    require "json"
    rows = ARGV.grep(/\.json\z/).map { |path| JSON.parse(File.read(path)) }
    puts JSON.generate("scenarios" => rows.map { |row| {"name" => row["name"], "status" => "failed", "reason" => row.slice("width", "steps").to_json} })
  RUBY

  def test_a_plans_steps_are_done_and_its_ids_come_back
    rows = review(['{"open": "web/index.html", "width": 375}', '{"see": ".total"}'])
    assert_equal [{"id" => "B1", "status" => "failed", "reason" => '{"width":375,"steps":[{"see":".total"}]}'}], rows
  end

  # As a failed scenario it would go back to BUILD, which cannot change the plan.
  def test_a_step_that_nobody_can_do_stops_the_run
    ["Open the page", '{"hover": ".total"}', '{"see": ".total"}'].each { |step| assert_raises(Giraffe::Error, step) { review([step]) } }
  end

  private

  def review(steps)
    planned = [{"id" => "B1", "name" => "Phone", "steps" => steps}]
    in_shop { ReviewApp.new({"GIRAFFE_ACTION" => "scenarios", "GIRAFFE_SCENARIOS" => JSON.generate(planned)}).call.fetch("scenarios") }
  end

  def in_shop(&)
    Dir.mktmpdir do |repo|
      FileUtils.mkdir_p(File.join(repo, "bin"))
      File.write(File.join(repo, "bin", "browser-check"), CHECK)
      Dir.chdir(repo, &)
    end
  end
end

# Chrome runs once, outside every sandbox, for whatever asks for it in a trial.
class LifecycleChromeDeskTest < Minitest::Test
  include Giraffe::Eval::Lifecycle

  # As Chrome does on a Mac, it takes no picture for a name without an image type.
  class Browser
    def dom(document) = "<html>#{document}</html>"
    def picture(_document, path:, width:) = path.end_with?(".png") && width.positive? && File.binwrite(path, "PNG #{width}")
  end

  # With where it came from, or the copy that Chrome opens would find no styles and no scripts.
  def test_a_page_comes_back_as_text
    open_page { |root| assert_equal "<html><base href=\"file://#{root}/\">hello</html>", ask(root) }
  end

  def test_a_picture_lands_where_it_was_asked_for
    open_page do |root|
      ask(root, "--window-size=500,780", "--screenshot=#{root}/shot.png")
      assert_equal "PNG 500", File.read(File.join(root, "shot.png"))
    end
  end

  # What went wrong must not look like a picture, or like a page.
  def test_a_picture_that_failed_leaves_no_file
    open_page do |root|
      assert_raises(SystemExit) { ask(root, "--window-size=0,780", "--screenshot=#{root}/shot.png") }
      refute_path_exists File.join(root, "shot.png")
    end
  end

  private

  def open_page
    Dir.mktmpdir do |root|
      File.write(File.join(root, "page.html"), "hello")
      Chrome::Desk.new(root, browser: ->(_tray) { Browser.new }).serve { yield(root) }
    end
  end

  def ask(root, *flags) = capture_io { Chrome::Client.new([*flags, "file://#{root}/page.html"], desk: root).call }.first
end

# How the shop's browser check runs Chrome.
class LifecycleShopChromeTest < Minitest::Test
  FAKE = "#!/bin/sh\necho '<p>drawn</p></html>'\n"

  # macOS answers EPERM, not ESRCH, about a process group whose processes have all ended.
  def test_a_chrome_that_ended_by_itself_is_no_failure_on_a_mac
    Dir.mktmpdir do |dir|
      path = File.join(dir, "chrome").tap { |file| File.write(file, FAKE, perm: 0o755) }
      Browser::Chrome.stub(:path, path) { Process.stub(:kill, ->(*) { raise Errno::EPERM }) { assert_includes Browser::Chrome.new.dom(""), "drawn" } }
    end
  end
end
