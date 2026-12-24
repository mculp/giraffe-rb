# frozen_string_literal: true

require_relative "support/lifecycle_play"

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
