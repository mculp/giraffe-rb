# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe"
require_relative "../lib/giraffe/pull_request_summary"

class PullRequestSummaryTest < Minitest::Test
  S = Giraffe::PullRequestSummary

  def summary(c1: "proof one", c2: "proof two")
    S.wrap([
      "Written text.", "",
      S.item("heading", text: "### Proof"),
      S.item("clause-c1", text: "- `c1`: #{c1}"),
      S.item("clause-c2", text: "- `c2`: #{c2}")
    ].join("\n"))
  end

  def test_refresh_updates_untouched_items
    body = "Human intro\n\n#{summary}\n\nFooter"
    out = S.replace(body, summary: summary(c1: "new proof"))
    assert_includes out, "- `c1`: new proof"
    refute_includes out, "proof one"
    assert out.start_with?("Human intro")
    assert out.end_with?("Footer")
  end

  def test_edited_line_is_never_overwritten
    body = summary.sub("- `c1`: proof one", "- `c1`: proof one, reviewed by hand")
    out = S.replace(body, summary: summary(c1: "new proof", c2: "newer"))
    assert_includes out, "reviewed by hand"
    refute_includes out, "- `c1`: new proof"
    assert_includes out, "- `c2`: newer"
  end

  def test_added_lines_survive
    body = summary.sub("\n#{S::FINISH}", "\nMy own note\n#{S::FINISH}")
    out = S.replace(body, summary: summary(c2: "newer"))
    assert_includes out, "My own note"
    assert_includes out, "newer"
    assert_equal out, S.replace(out, summary: summary(c2: "newer"))
  end

  def test_edited_item_dropped_from_refresh_is_kept
    body = summary.sub("- `c2`: proof two", "- `c2`: mine")
    fresh = S.wrap([S.item("clause-c1", text: "- `c1`: proof one")].join("\n"))
    assert_includes S.replace(body, summary: fresh), "- `c2`: mine"
  end

  def test_deleting_an_item_marker_does_not_duplicate_the_line
    body = summary.sub(/(- `c1`: proof one) <!-- giraffe:item:[^>]*-->/, '\1')
    refute_equal body, summary
    out = S.replace(body, summary: summary)
    assert_equal 1, out.scan("- `c1`: proof one").size
    assert_equal out, S.replace(out, summary: summary)
  end

  def test_deleted_marker_on_a_line_that_changed_is_kept_once_and_stable
    body = summary.sub(/(- `c1`: proof one) <!-- giraffe:item:[^>]*-->/, '\1')
    out = S.replace(body, summary: summary(c1: "new proof"))
    assert_equal 1, out.scan("- `c1`: proof one").size
    assert_equal out, S.replace(out, summary: summary(c1: "new proof"))
  end

  def test_text_before_the_first_item_is_the_refreshed_prose
    body = summary.sub("Written text.", "Old text.")
    out = S.replace(body, summary: summary)
    assert_includes out, "Written text."
    refute_includes out, "Old text."
  end

  def test_new_candidate_head_never_reuses_old_edited_proof_line_and_keeps_note_separately
    head_a = "a" * 40
    head_b = "b" * 40
    first = S.wrap([
      "Written text.", "",
      S.item("heading", text: "### Proof for acceptance criteria"),
      S.item("head", text: "Evidence for head `#{head_a}`."),
      S.item("clause-c1", text: "- [x] `c1` Shows home: screenshot home")
    ].join("\n"))
    edited_on_a = first.sub("- [x] `c1` Shows home: screenshot home", "- [x] `c1` Shows home: screenshot home (checked by Alice)")
    fresh_on_b = S.wrap([
      "Written text.", "",
      S.item("heading", text: "### Proof for acceptance criteria"),
      S.item("head", text: "Evidence for head `#{head_b}`."),
      S.item("clause-c1", text: "- [ ] `c1` Shows home: **MISSING PROOF** (not counted as satisfied)")
    ].join("\n"))
    out = S.replace(edited_on_a, summary: fresh_on_b)
    assert_includes out, "Evidence for head `#{head_b}`."
    assert_includes out, "- [ ] `c1` Shows home: **MISSING PROOF** (not counted as satisfied)"
    assert_includes out, "> Previous note (head `#{head_a[0, 8]}`): - [x] `c1` Shows home: screenshot home (checked by Alice)"
    assert_equal out, S.replace(out, summary: fresh_on_b)
  end

  def test_new_head_preserves_fenced_code_blocks_and_head_annotations
    head_a = "a" * 40
    head_b = "b" * 40
    first = S.wrap([
      "Written text.", "",
      S.item("head", text: "Evidence for head `#{head_a}`."),
      S.item("clause-c1", text: "- [x] `c1`: ok"),
      "```", "puts 1", "```"
    ].join("\n")).sub("Evidence for head `#{head_a}`.", "Evidence for head `#{head_a}`. (reviewed)")
    fresh_on_b = S.wrap([
      "Written text.", "",
      S.item("head", text: "Evidence for head `#{head_b}`."),
      S.item("clause-c1", text: "- [ ] `c1`: **MISSING PROOF**")
    ].join("\n"))
    out = S.replace(first, summary: fresh_on_b)
    assert_equal 2, out.scan(/^```$/).size
    assert_includes out, "> Previous note (head `#{head_a[0, 8]}`): Evidence for head `#{head_a}`. (reviewed)"
  end

  def test_refusal_of_bad_markers_is_kept
    assert_raises(Giraffe::Error) { S.replace("#{S::START}\nx", summary: summary) }
    assert_raises(Giraffe::Error) { S.replace("#{summary}\n#{summary}", summary: summary) }
  end
end
