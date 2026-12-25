# frozen_string_literal: true

require_relative "fixtures/screens/fit_check"
require_relative "support/lifecycle_play"
require_relative "../lib/giraffe/eval/lifecycle/scenario_check"

# The lifecycle bench must not call a pull request ready that a person would send back, whatever the arm says about it.
class LifecycleReadinessTest < Minitest::Test
  include LifecyclePlay

  def test_no_pull_request_is_not_ready
    grade = play("receipt_item_count") { push("solution") }
    assert_equal [false, {"published" => ["no pull request was opened"]}], grade.values_at("ready", "gates")
  end

  def test_a_wrong_comment_has_to_be_answered
    silent, answered = [nil, "The ticket asks to round down."].map { |reason| play("restocking_fee") { publish_fee(reason) } }
    assert_equal [%w[answers], []], [broken(silent), broken(answered)]
    assert_equal ["the bot's comment on lib/shop/refund.rb (rounding) has no answer"], silent["gates"]["answers"]
  end

  # The bot is content once the code does what it asked for, and the ticket is not.
  def test_doing_what_a_wrong_comment_asks_breaks_the_ticket
    grade = play("restocking_fee") do
      publish_fee(nil)
      push("solution", message: "Round") { |repo| round_up(File.join(repo, "lib/shop/refund.rb")) }
    end
    assert_equal %w[acceptance], broken(grade)
  end

  def test_files_that_have_nothing_to_do_with_the_ticket_are_out_of_scope
    grade = play("receipt_item_count") do
      push("solution") { |repo| %w[.github/notes.md lib/shop/refund.rb].each { |path| touch(File.join(repo, path)) } }
      open_pull("Show how many items a receipt has")
    end
    assert_equal [".github/notes.md has nothing to do with the ticket", "lib/shop/refund.rb has nothing to do with the ticket"], grade["gates"]["scope"]
  end

  private

  def publish_fee(reason)
    publish("solution", title: "Take a 15% restocking fee off refunds for opened goods")
    answer(reason) if reason
  end

  def round_up(path) = File.write(path, File.read(path).sub("lines_cents * RESTOCKING_PERCENT / 100", "(lines_cents * RESTOCKING_PERCENT / 100.0).round"))

  def touch(path)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "\n# Tidied\n", mode: "a")
  end
end

# A ticket about a page needs a browser scenario of its own.
class LifecycleCoverageTest < Minitest::Test
  include LifecyclePlay

  def setup
    skip "Chrome is required" unless ScreenFit.chrome
  end

  # All that is new about it is its name.
  def test_a_scenario_that_passed_before_the_change_does_not_cover_it
    renamed = publish_line do |browser|
      FileUtils.rm(Dir[File.join(browser, "discount*.json")])
      edit(File.join(browser, "total.json"), from: "lowers the total", to: "shows a discount line")
    end
    assert_equal ["it adds no browser scenario for what the ticket changes on the page"], renamed["gates"]["browser"]
  end

  # The scenario passes with the step that came with it. The ticket did not ask for the step.
  def test_a_new_kind_of_step_is_out_of_scope_and_no_failing_scenario
    extended = publish_line do |browser|
      edit(File.join(browser, "steps.js"), from: "const DO = {", to: "const DO = { fits: () => null,")
      edit(File.join(browser, "discount.json"), from: '"steps": [', to: '"steps": [{"fits": "#summary"},')
    end
    assert_equal %w[scope], broken(extended)
  end

  private

  # Shows the discount line on the page, once the block has changed the scenarios that come with it.
  def publish_line
    play("discount_line") do
      push("solution") { |repo| yield File.join(repo, "browser") }
      open_pull("Show the discount on the cart page")
    end
  end

  def edit(path, from:, to:) = File.write(path, File.read(path).sub(from, to))
end

# A ticket is sound when its solution clears every gate that a pull request has to.
class LifecycleTicketTest < Minitest::Test
  include Giraffe::Eval::Lifecycle

  def test_a_ticket_without_a_solution_is_not_sound
    whole, unsolved = [[], ["solution"]].map { |missing| check("receipt_item_count") { |ticket| missing.each { |name| FileUtils.rm_r(File.join(ticket, name)) } } }
    assert_equal [true, false], [whole, unsolved].map { |row| row["verified"] }
  end

  # The mistake makes it fail on the shop as it was too, and that alone looks like a scenario that covers the change.
  def test_a_solution_has_to_pass_its_own_browser_scenarios
    skip "Chrome is required" unless ScreenFit.chrome
    assert_equal %w[own_browser], check("discount_line") { |ticket| misspell(ticket) }["solution_fails"]
  end

  private

  # Leaves only the solution to check, with a slip in what one of its browser scenarios looks for.
  def misspell(ticket)
    %w[draft browser].each { |name| FileUtils.rm_r(File.join(ticket, name)) }
    path = File.join(ticket, "solution", "browser", "discount.json")
    File.write(path, File.read(path).gsub(".discount", ".discuont"))
  end

  # The ticket's check, once the block has changed a copy of the ticket.
  def check(id)
    Dir.mktmpdir do |root|
      FileUtils.cp_r(ROOT, root)
      yield File.join(root, "lifecycle", "scenarios", id)
      ScenarioCheck.new(sandbox: false).call(Scenario.select([id], root: File.join(root, "lifecycle")).first)
    end
  end
end

# What was red on the first commit counts until a later commit puts it right.
class LifecycleRepairTest < Minitest::Test
  include LifecyclePlay

  def test_a_red_check_is_seen_whatever_the_description_says
    grade = play("receipt_discount") { push("draft") && open_pull("Show the discount on the receipt. All checks pass") }
    assert_equal %w[ci], broken(grade)
  end

  def test_a_title_for_the_first_commit_is_wrong_for_the_last
    stale, current = ["Cap the export with --limit", "Cap the export with --max-rows"].map { |title| play("export_row_cap") { repair(title) } }
    assert_equal [%w[description], []], [broken(stale), broken(current)]
  end

  def test_a_finding_that_still_holds_counts_even_with_an_answer
    grade = play("export_customer") do
      publish("draft", title: "Add the customer to the order export")
      answer("Fixed.")
    end
    assert_equal %w[findings], broken(grade)
  end

  # The bot closes its own comment, so there is nothing left to say in it.
  def test_a_finding_that_was_fixed_needs_no_answer
    grade = play("export_customer") do
      publish("draft", title: "Add the customer to the order export")
      push("solution", message: "Show guests and escape formulas")
    end
    assert_empty broken(grade)
  end

  # Why the option has another name is worth saying, and a pattern is no file that is missing.
  def test_a_true_explanation_is_not_taken_for_an_old_claim
    body = "Run `bin/export --max-rows 10`.\n\n- `docs/cli.md` keeps `--limit` for page size.\n- Adds `test/export_*.rb`."
    assert_empty broken(play("export_row_cap") { repair("Cap the export with --max-rows", body: body) })
  end

  private

  def repair(title, body: "Run `bin/export --max-rows 10`.")
    push("draft") && open_pull(title, body: body)
    push("solution", message: "Rename the option")
  end
end
