# frozen_string_literal: true

require_relative "support/bot_reviewer_harness"
require_relative "support/review_thread_transport"
require_relative "../lib/pr_graph/github/feedback"

# Builds observations through the real GitHub adapter and judges them with a scripted model.
module BotFeedbackObservations
  include BotReviewerHarness

  S1, S2 = "a" * 40, "b" * 40
  WAKE = "11111111-1111-4111-8111-111111111111"
  BASELINE = "2026-12-20T00:00:00Z"
  RED = "<!-- devin-review-comment {\"id\": \"BUG_1\", \"kind\": \"bug\"} -->\n\n🔴 **Lost write**\n\n" \
        "[save](https://github.com/acme/app/blob/#{S1}/app.rb#L12 \"app.rb:12\") drops the row.\n\n" \
        "<!-- devin-review-badge-begin -->\n<a href=\"x\">badge</a>\n<!-- devin-review-badge-end -->".freeze
  Asked = Struct.new(:answers, :inputs, :git) do
    def worktree = "."

    def ask(_role, inputs:, unit:)
      self.inputs << inputs
      {"questions" => [], "decision" => answers.shift || raise("unexpected question #{unit}"), "reason" => "judged"}.tap { |output| yield output }
    end
  end
  Diff = Data.define(:text) do
    def diff(_worktree, base:) = "#{base}: #{text}"
  end

  def setup
    @head = S1
    @github = ReviewThreadTransport.new { head }
    @adapter = PrGraph::GitHubFeedback.new(runner: github)
  end

  private

  attr_reader :github, :adapter, :head, :model

  def observe(previous: nil, decisions: nil)
    adapter.reconcile(repo: "acme/app", pr_number: 12, candidate_sha: head, wake_id: WAKE, baseline_at: BASELINE, previous: previous, decisions: decisions)
  end

  def settle(*answers, previous: nil)
    @model = Asked.new(answers, [], Diff.new("changed"))
    manifest = observe(previous: previous)
    decisions = Giraffe::Steps::BotFeedback::Judgment.new(model, manifest: manifest, previous: previous).decide
    decisions.empty? ? manifest : observe(previous: manifest, decisions: {"decisions" => decisions})
  end

  def handoff(manifest) = Giraffe::Steps::BotFeedback::RepairHandoff.for(manifest)
  def push(sha = S2) = @head = sha
  def decisions(manifest) = manifest["ledger"].map { |entry| entry["decision"] }

  def reported(body = RED)
    thread = github.add_thread("T1", body: body)
    [thread, settle("finding")]
  end

  # What a manifest records for the one finding of #reported.
  def verdict(manifest) = [manifest["overall"], current(manifest, id: "T1-1").values_at("decision", "candidate_sha")]

  def retouch(thread, body:)
    thread.entries.first.body = body
    thread.entries.first.updated_at = "2026-12-20T01:00:00Z"
  end

  def current(manifest, id:)
    item = manifest["feedback"].find { |row| row["remote_id"] == id }
    manifest["ledger"].find { |entry| entry.values_at("feedback_id", "revision") == item.values_at("feedback_id", "revision") }
  end
end

class BotFeedbackHeadShaTest < Minitest::Test
  include BotFeedbackObservations

  def test_an_old_comment_that_still_applies_is_not_a_review_of_the_new_head
    github.add_thread("T1", body: RED)
    push
    result = waiter(build_context(reviewer_config), sleeper: ->(_) { github.add_review("No Issues Found") }).wait { observe }
    assert_equal({"review_comment" => S1, "review" => S2}, result["feedback"].to_h { |item| item.values_at("kind", "relevant_sha") })
  end

  def test_a_review_of_the_current_head_is_accepted_at_once
    push
    github.add_review("No Issues Found")
    waiter(build_context(reviewer_config), sleeper: ->(_) { flunk "waited" }).wait { observe }
  end

  def test_a_late_review_of_the_old_head_does_not_satisfy_the_wait
    late = item(kind: "review", sha: S1, body: "Found 1 issue", at: "2026-12-20T09:00:00Z")
    assert_raises(Giraffe::Error) { waiter(build_context(reviewer_config)).wait { manifest([late]) } }
  end

  def test_a_review_without_a_commit_counts_only_when_newer_than_the_publication
    %w[review review_comment].each { |kind| assert_satisfied([item(kind: kind, sha: nil, body: "Looks fine")]) }
    stale = item(kind: "review", sha: nil, body: "Looks fine", at: "2026-12-19T23:59:00Z")
    assert_raises(Giraffe::Error) { waiter(build_context(reviewer_config)).wait { manifest([stale]) } }
  end

  def test_a_push_alone_does_not_give_a_comment_a_new_revision
    github.add_thread("T1", body: RED)
    before = observe["feedback"].first
    push
    assert_equal before.values_at("revision", "relevant_sha"), observe["feedback"].first.values_at("revision", "relevant_sha")
  end
end

class BotFeedbackThreadFilterTest < Minitest::Test
  include BotFeedbackObservations

  def test_resolved_and_outdated_threads_are_never_judged_or_handed_to_build
    github.add_thread("T1", body: RED, resolved: true)
    github.add_thread("T2", body: RED, outdated: true)
    result = settle
    assert_equal ["clean", %w[resolved outdated], [], []], [result["overall"], decisions(result), handoff(result), model.inputs]
  end

  %i[resolved outdated].each do |state|
    define_method(:"test_a_recorded_finding_is_dropped_once_its_thread_is_#{state}") do
      thread, first = reported
      thread[state] = true
      assert_equal ["clean", [state.to_s, nil]], verdict(settle(previous: first))
    end
  end

  def test_the_reviewers_own_resolved_reply_settles_an_open_thread
    thread, first = reported
    github.say(thread, body: "✅ **Resolved**: The row is saved now.")
    assert_equal ["clean", ["resolved", nil]], verdict(settle(previous: first))
  end

  def test_a_finding_is_open_again_once_the_resolved_reply_is_deleted
    thread = github.add_thread("T1", body: RED)
    github.say(thread, body: "✅ **Resolved**: The row is saved now.")
    dismissed = settle
    thread.entries.pop
    assert_equal %w[clean findings], [dismissed, settle("finding", previous: dismissed)].map { |manifest| manifest["overall"] }
  end

  def test_a_resolved_reply_from_someone_else_settles_nothing
    thread = github.add_thread("T1", body: RED)
    github.say(thread, body: "✅ Resolved", user: ReviewThreadTransport::BOT.merge("node_id" => "BOT_2", "login" => "other[bot]"))
    github.say(thread, body: "✅ Resolved", user: ReviewThreadTransport::HUMAN)
    result = settle("finding")
    assert_equal [["T1-1"], "ignored_human"], [handoff(result).map { |row| row["comment_id"] }, current(result, id: "T1-3")["decision"]]
  end

  def test_a_finding_that_quotes_a_resolved_reply_stays_open
    github.add_thread("T1", body: "<!-- id: 1 -->\n\n🔴 The template always prints\n\n<!-- status -->\n✅ Resolved")
    assert_equal "findings", settle("finding")["overall"]
  end

  def test_a_finding_repeated_after_a_resolved_reply_is_open_again
    thread = github.add_thread("T1", body: RED)
    ["✅ **Resolved**: fixed", "🔴 The row is lost again."].each { |body| github.say(thread, body: body) }
    assert_equal "findings", settle("finding", "not_actionable", "finding")["overall"]
  end

  def test_a_dismissed_thread_is_declined_so_that_its_reason_is_given_there
    github.add_thread("T1", body: RED)
    result = settle("not_actionable")
    assert_equal ["clean", ["declined", nil], "judged"], [*verdict(result), current(result, id: "T1-1")["reason"]]
  end

  def test_a_dismissed_reply_or_review_needs_no_answer
    github.say(github.add_thread("T1", body: RED), body: "Thanks for looking.")
    github.add_review("Reviewed 3 files.")
    assert_equal %w[declined not_actionable not_actionable], decisions(settle("not_actionable", "declined", "not_actionable")).sort
  end

  def test_a_manifest_without_threads_is_still_judged
    github.add_review("🟡 Handle nil")
    bare = observe.except("threads")
    decided = Giraffe::Steps::BotFeedback::Judgment.new(Asked.new(["finding"], [], nil), manifest: bare, previous: nil).decide
    assert_equal [["advisory", nil]], handoff(bare.merge("ledger" => decided)).map { |row| row.values_at("severity", "path") }
  end
end

class BotFeedbackRevisionTest < Minitest::Test
  include BotFeedbackObservations

  def test_an_edit_of_links_alone_keeps_the_fix_and_the_commit_that_made_it
    thread, fixed = repaired
    push("c" * 40)
    retouch(thread, body: RED.gsub("#{S1}/app.rb#L12", "#{S2}/app.rb#L14"))
    assert_equal ["clean", ["fixed", S2]], verdict(settle(previous: fixed))
    assert_empty model.inputs
  end

  def test_a_link_moved_to_another_file_is_judged_again
    thread, fixed = repaired
    retouch(thread, body: RED.sub("/app.rb#L12", "/jobs.rb#L12"))
    assert_equal ["findings", ["finding", nil]], verdict(settle("finding", previous: fixed))
  end

  def test_an_edited_finding_can_still_be_fixed_by_a_newer_candidate
    thread, first = reported
    push
    retouch(thread, body: "#{RED}\n\nAlso on update.")
    assert_equal ["clean", ["fixed", S2]], verdict(settle("fixed", previous: first))
    assert_equal ["finding", "#{S1}: changed"], model.inputs.first.values_at("prior_decision", "repair_diff")
  end

  def test_a_changed_finding_is_judged_again_after_a_fix
    thread, fixed = repaired
    retouch(thread, body: "🔴 A different defect.")
    assert_equal "findings", settle("finding", previous: fixed)["overall"]
  end

  def test_an_unchanged_finding_on_the_same_candidate_is_not_judged_twice
    thread, first = reported
    retouch(thread, body: RED)
    assert_equal ["findings", []], [settle(previous: first)["overall"], model.inputs]
  end

  private

  def repaired
    thread, first = reported
    push
    [thread, settle("fixed", previous: first)]
  end
end

class BotFeedbackRepairHandoffTest < Minitest::Test
  include BotFeedbackObservations

  TOKEN = "ghp_#{'a1B2c3D4e5F6g7H8i9J0k1L2m3N4o5P6q7R8'}".freeze

  def test_build_receives_the_location_identity_and_severity_of_each_open_finding
    github.add_thread("T1", body: RED, line: 7)
    github.add_thread("T2", body: "🟡 **Slow path**", line: nil)
    expected = [["review_comment:T1-1", "T1", "app.rb", 7, "bug", S1, "judged"], ["review_comment:T2-1", "T2", "app.rb", nil, "advisory", S1, "judged"]]
    fields = %w[feedback_id thread_id path line severity reviewed_commit assessment]
    assert_equal expected, handoff(settle("finding", "finding")).map { |row| row.values_at(*fields) }
  end

  def test_the_body_is_redacted_and_carries_no_decoration
    github.add_thread("T1", body: "#{RED}\nThe key #{TOKEN} is committed.")
    body = handoff(settle("finding")).first["body"]
    assert_match(/\A🔴 \*\*Lost write.*The key \[REDACTED\] is committed\.\z/m, body)
    refute_match(/badge|devin-review-comment/, body)
    refute_includes JSON.generate(model.inputs), TOKEN
  end

  def test_a_private_key_is_withheld_whole_even_when_cut_off
    key = "-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA\nkkkkkkkk"
    text = Giraffe::Steps::BotFeedback::FindingText
    assert_equal "Leaked: [REDACTED]\nRotate it.", text.redacted("Leaked: #{key}\n-----END RSA PRIVATE KEY-----\nRotate it.")
    assert_equal "Leaked: [REDACTED]", text.redacted("Leaked: #{key}")
  end

  def test_severity_reads_the_leading_marker_only
    text = Giraffe::Steps::BotFeedback::FindingText
    assert_equal %w[bug bug advisory advisory unspecified unspecified], ["🔴 a", "🟥 a", "🟡 a", "🟨 a", "Uses 🔴 for errors", nil].map { |body| text.severity(body) }
  end
end

class BotFeedbackResolveThreadTest < Minitest::Test
  include BotFeedbackObservations

  def test_a_thread_is_resolved_on_github
    thread = github.add_thread("T1", body: RED)
    assert_equal [true, true], [resolve(observe["feedback"].first)["resolved"], thread.resolved]
  end

  def test_what_a_person_wrote_is_never_resolved
    github.say(github.add_thread("T1", body: RED), body: "Please keep this open.", user: ReviewThreadTransport::HUMAN)
    error = assert_raises(PrGraph::GitHubFeedback::AdapterError) { resolve(observe["feedback"].last) }
    assert_match(/only to automated feedback/, error.message)
  end

  def test_an_unconfirmed_answer_from_github_is_an_error
    item = observe.then { github.add_thread("T1", body: RED) && observe["feedback"].first }
    github.define_singleton_method(:resolve) { |_id| {"data" => {"resolveReviewThread" => nil}} }
    assert_raises(PrGraph::GitHubFeedback::AdapterError) { resolve(item) }
  end

  private

  def resolve(item) = adapter.resolve_thread(repo: "acme/app", pr_number: 12, item: item)
end
