# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe"
require_relative "../lib/giraffe/pull_request_summary"

class PullRequestSummaryTest < Minitest::Test
  S = Giraffe::PullRequestSummary

  private def summary(c1: "proof one", c2: "proof two")
    items = [S.item("heading", text: "### Proof"), S.item("clause-c1", text: "- `c1`: #{c1}"), S.item("clause-c2", text: "- `c2`: #{c2}")]
    S.wrap(["Written text.", "", *items].join("\n"))
  end

  def test_a_quote_counts_only_in_the_part_that_the_audit_names
    text = {"title" => "SHOP-17: Cap an export", "body" => "Adds a cap.", "quotes" => ["SHOP-17"]}
    ["title", "text"].each { |part| assert_equal text, requested(part).check!(text) }
    assert_raises(Giraffe::InvalidOutput) { requested("description").check!(text) }
  end

  private def requested(part)
    row = {"evidence" => [{"ref" => "pull request #{part}", "note" => "the ticket's number"}]}
    Giraffe::RequestedText.new({"ac_audit" => {"clauses" => [row], "missed" => []}})
  end

  def test_refresh_updates_untouched_items
    body = "Human intro\n\n#{summary}\n\nFooter"
    out = S.replace(body, summary: summary(c1: "new proof"))
    assert_replaced_proof(out)
    assert out.start_with?("Human intro")
    assert out.end_with?("Footer")
  end

  private def assert_replaced_proof(out)
    assert_includes out, "- `c1`: new proof"
    refute_includes out, "proof one"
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
end

class PullRequestSummaryHeadTest < Minitest::Test
  S = Giraffe::PullRequestSummary

  private def summary
    items = [S.item("heading", text: "### Proof"), S.item("clause-c1", text: "- `c1`: proof one"), S.item("clause-c2", text: "- `c2`: proof two")]
    S.wrap(["Written text.", "", *items].join("\n"))
  end

  def test_new_candidate_head_never_reuses_old_edited_proof_line_and_keeps_note_separately
    head_a, head_b, edited_on_a = edited_evidence
    fresh_on_b = acceptance_proof(head_b, line: "- [ ] `c1` Shows home: **MISSING PROOF** (not counted as satisfied)")
    out = S.replace(edited_on_a, summary: fresh_on_b)
    assert_replaced_head(out: out, head_b: head_b, head_a: head_a, fresh_on_b: fresh_on_b)
  end

  private def edited_evidence
    head_a = "a" * 40
    head_b = "b" * 40
    first = acceptance_proof(head_a, line: "- [x] `c1` Shows home: screenshot home")
    edited_on_a = first.sub("- [x] `c1` Shows home: screenshot home", "- [x] `c1` Shows home: screenshot home (checked by Alice)")
    [head_a, head_b, edited_on_a]
  end

  private def acceptance_proof(head, line:)
    heading = S.item("heading", text: "### Proof for acceptance criteria")
    S.wrap(["Written text.", "", heading, head_item(head), S.item("clause-c1", text: line)].join("\n"))
  end

  private def head_item(head) = S.item("head", text: "Evidence for head `#{head}`.")

  private def assert_replaced_head(out:, head_b:, head_a:, fresh_on_b:)
    assert_includes out, "Evidence for head `#{head_b}`."
    assert_includes out, "- [ ] `c1` Shows home: **MISSING PROOF** (not counted as satisfied)"
    assert_includes out, "> Previous note (head `#{head_a[0, 8]}`): - [x] `c1` Shows home: screenshot home (checked by Alice)"
    assert_equal out, S.replace(out, summary: fresh_on_b)
  end

  def test_new_head_preserves_fenced_code_blocks_and_head_annotations
    head_a = "a" * 40
    head_b = "b" * 40
    first = reviewed_head(head_a)
    fresh = S.wrap(["Written text.", "", head_item(head_b), S.item("clause-c1", text: "- [ ] `c1`: **MISSING PROOF**")].join("\n"))
    assert_fences_and_notes(first: first, fresh_on_b: fresh, head_a: head_a)
  end

  private def reviewed_head(head)
    proof = S.item("clause-c1", text: "- [x] `c1`: ok")
    original = S.wrap(["Written text.", "", head_item(head), proof, "```", "puts 1", "```"].join("\n"))
    original.sub("Evidence for head `#{head}`.", "Evidence for head `#{head}`. (reviewed)")
  end

  private def assert_fences_and_notes(first:, fresh_on_b:, head_a:)
    out = S.replace(first, summary: fresh_on_b)
    assert_equal 2, out.scan(/^```$/).size
    assert_includes out, "> Previous note (head `#{head_a[0, 8]}`): Evidence for head `#{head_a}`. (reviewed)"
  end

  def test_refusal_of_bad_markers_is_kept
    assert_raises(Giraffe::Error) { S.replace("#{S::START}\nx", summary: summary) }
    assert_raises(Giraffe::Error) { S.replace("#{summary}\n#{summary}", summary: summary) }
  end
end
