# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "tmpdir"
require_relative "../lib/giraffe/observer"
require_relative "support/observer_artifact_fixture"

class ObserverArtifactSelectionTest < Minitest::Test
  include ObserverArtifactFixture

  def test_the_directory_cli_takes_only_the_selected_ids
    command = assert_cli_selection
    [["--after", "1"], ["extra"], ["--config", "/other"]].each { |args| assert_invalid_cli_args(command, args: args) }
  end

  private def assert_invalid_cli_args(command, args:)
    out, err, process = Open3.capture3(*command, *args)
    refute process.success?
    assert_empty out
    refute_includes err, root
  end

  private def assert_cli_selection
    record = review("Review from a restored run")
    command = [RbConfig.ruby, File.expand_path("../bin/giraffe", __dir__), "artifact",
               journal.id, record.fetch("artifact_id"), "--runs-dir", root]
    assert_cli_artifact(command, record: record)
    command
  end

  private def assert_cli_artifact(command, record:)
    out, err, process = Open3.capture3(*command)
    assert process.success?, err
    assert_equal read(record), JSON.parse(out)
  end

  def test_returns_the_requested_previous_attempt_and_preserves_the_journal
    first, second = review_history
    before = Dir.glob(File.join(root, "**", "*")).to_h { |path| [path, [File.size(path), File.mtime(path)]] }

    assert_previous_review(first: first, second: second)
    assert_unchanged_journal(before)
  end

  private def review_history
    first = review("First complete review")
    second = review("Second complete review")
    journal.supersede(second, older: first)
    [first, second]
  end

  private def assert_previous_review(first:, second:)
    result = read(first)

    expected = first.slice("run_id", "artifact_id", "family", "content_sha256", "content_bytes")
                    .merge("schema_version" => 1, "content" => {"reviews" => [{"summary" => "First complete review"}]}, "limited" => false)
    assert_equal expected, result
    assert_equal "Second complete review", read(second).dig("content", "reviews", 0, "summary")
  end

  private def assert_unchanged_journal(before)
    after = Dir.glob(File.join(root, "**", "*")).to_h { |path| [path, [File.size(path), File.mtime(path)]] }
    assert_equal before, after
    refute File.exist?(File.join(journal.directory, "absent.sqlite"))
  end
end

class ObserverDeliveryArtifactTest < Minitest::Test
  include ObserverArtifactFixture

  def test_delivery_artifact_previews_show_gate_evidence_and_withhold_raw_content
    DELIVERY_SHAPES.each { |node, family, allowed, hidden| assert_delivery_shape(node, family: family, allowed: allowed, hidden: hidden) }
  end

  DELIVERY_SHAPES = [
    ["CI-WATCH", "ci_result", {"overall" => "passed", "checks" => [{"state" => "passed"}]},
     {"checks" => [{"state" => "passed", "details_url" => PRIVATE}]}],
    ["BOT-FEEDBACK", "bot_feedback", {"overall" => "clean", "feedback" => [{"kind" => "review"}]},
     {"feedback" => [{"kind" => "review", "body" => PRIVATE}]}],
    ["VALIDATE", "validation", {"exit_code" => 0}, {"excerpt" => PRIVATE, "command" => [PRIVATE]}],
    ["REVIEW-APP", "browser_review", {"seed_manifest" => {"script_sha256" => "a" * 64}},
     {"deployment" => {"url" => PRIVATE}}],
    ["DESC-SYNC", "description", {"edited" => false, "body_sha256" => "b" * 64}, {"body" => PRIVATE}],
    ["DONE", "done_manifest", {"gates" => [{"node" => "CI-WATCH", "status" => "completed"}]},
     {"outcome_coverage" => {"private_context" => PRIVATE}}]
  ].freeze

  private def assert_delivery_shape(node, family:, allowed:, hidden:)
    source = allowed.merge(hidden).merge("candidate_sha" => SHA)
    preview = read(journal.add(node, family: family, content: source))
    assert_equal allowed.merge("candidate_sha" => SHA), preview.fetch("content"), family
    assert preview["limited"], family
  end
end

class ObserverArtifactMembershipTest < Minitest::Test
  include ObserverArtifactFixture

  def test_requires_exact_ids_and_run_membership_even_if_blob_exists_in_both
    record = review("Only belongs to the first run")
    reject_blob_from_another_run(record)
    reject_invalid_ids(record)

    reject_duplicate_run_identity(record)
  end

  private def reject_blob_from_another_run(record)
    other = Journal.new(root)
    FileUtils.mkdir_p(File.dirname(other.blob(record)))
    FileUtils.cp(journal.blob(record), other.blob(record))
    refusal("artifact_unavailable") { read(record, run_id: other.id) }
  end

  private def reject_invalid_ids(record)
    refusal("artifact_unavailable") { read(record, run_id: "../outside") }
    refusal("artifact_unavailable") { reader.read(journal.id, artifact_id: nil) }
    refusal("artifact_unavailable") { reader.read(journal.id, artifact_id: SecureRandom.uuid) }
  end

  private def reject_duplicate_run_identity(record)
    FileUtils.cp_r(journal.directory, File.join(root, "duplicate"))
    refusal("artifact_unavailable") { read(record) }
  end
end

class ObserverArtifactFileSafetyTest < Minitest::Test
  include ObserverArtifactFixture

  def test_rejects_same_length_tamper_and_unsafe_file_types
    record = review("original")
    blob = journal.blob(record)
    original = reject_tampered_bytes(blob: blob, record: record)

    outside = reject_hard_link(original: original, blob: blob, record: record)
    reject_special_files(blob: blob, outside: outside, record: record)
  end

  private def reject_special_files(blob:, outside:, record:)
    reject_symlink(blob: blob, outside: outside, record: record)
    reject_fifo(blob: blob, record: record)
  end

  private def reject_tampered_bytes(blob:, record:)
    original = File.binread(blob)
    File.binwrite(blob, original.sub("original", "tampered"))
    refusal("artifact_unavailable") { read(record) }
    original
  end

  private def reject_hard_link(original:, blob:, record:)
    outside = File.join(root, "copied-blob")
    File.binwrite(outside, original)
    replace_with_hard_link(blob, outside: outside)
    refusal("artifact_unavailable") { read(record) }
    outside
  end

  private def replace_with_hard_link(blob, outside:)
    File.unlink(blob)
    File.link(outside, blob)
  end

  private def reject_symlink(blob:, outside:, record:)
    File.unlink(blob)
    File.symlink(outside, blob)
    refusal("artifact_unavailable") { read(record) }
  end

  private def reject_fifo(blob:, record:)
    File.unlink(blob)
    File.mkfifo(blob)
    refusal("artifact_unavailable") { read(record) }
  end

  def test_checks_the_digest_again_if_the_blob_changes_after_replay
    record = review("original")
    index = ChangingBlobIndex.new(Reader::RecordIndex.new)
    reader = Reader.new(root, index: index)
    refusal("artifact_unavailable") { reader.read(journal.id, artifact_id: record.fetch("artifact_id")) }
  end

  ChangingBlobIndex = Data.define(:index) do
    def lookup(run, artifact_id:)
      row = index.lookup(run, artifact_id: artifact_id)
      path = File.join(run.directory, row.fetch("content_ref"))
      File.binwrite(path, File.binread(path).sub("original", "tampered"))
      row
    end
  end

  def test_rejects_symlinked_blob_directory_and_escaped_record_reference
    record = review("Original")
    reject_symlinked_directory(record)

    reject_escaped_reference(record)
  end

  private def reject_symlinked_directory(record)
    directory = File.dirname(journal.blob(record))
    outside = File.join(root, "linked-artifacts")
    link_blob_directory(directory, outside: outside) do
      refusal("artifact_unavailable") { read(record) }
    end
  end

  private def link_blob_directory(directory, outside:)
    File.rename(directory, outside)
    File.symlink(outside, directory)
    yield
    File.unlink(directory)
    File.rename(outside, directory)
  end

  private def reject_escaped_reference(record)
    log = File.join(journal.directory, "run.artifacts.jsonl")
    row = record.merge("content_ref" => "../outside.artifacts/#{record.fetch('artifact_id')}.blob")
    File.write(log, JSON.generate(row) + "\n")
    refusal("artifact_unavailable") { read(record) }
  end
end

class ObserverArtifactReasoningTest < Minitest::Test
  include ObserverArtifactFixture

  def test_allows_nested_reasoning_and_omits_private_values_and_mistyped_shapes
    record = journal.add("VERIFY", family: "verification", content: FAILED_VERIFICATION)
    content = assert_public_verification(record)
    assert_nested_verification(content)

    assert_failed_baseline_preview
  end

  FAILED_VERIFICATION = {
    "candidate_sha" => SHA, "failures" => 1, "reason" => "A screen check failed: #{PRIVATE}", "settings" => PRIVATE,
    "checks" => [{"command" => [PRIVATE], "exit_code" => 1, "excerpt" => PRIVATE}],
    "screenshots" => [{"name" => "layout.png", "path" => "/home/user/private/layout.png", "image" => PRIVATE}],
    "spec_audit" => {"specs" => [{"behavior" => "Exercises a narrow layout", "mutation" => {"change" => PRIVATE, "result" => "fail"}}]},
    "ac_audit" => {"clauses" => [
      {"clause_id" => "O-1", "verdict" => "unmet", "reason" => "The action is clipped", "reply" => PRIVATE},
      {"clause_id" => "O-2", "verdict" => "met", "evidence" => [{"note" => {"operator_reply" => PRIVATE}, "ref" => "spec/view_spec.rb:4"}]},
      {"clause_id" => "O-3", "verdict" => "unverifiable", "reason" => "Stored under /home/user/private"}
    ]},
    "regression" => {"spec" => "spec/view_spec.rb", "base" => {"result" => "fail", "excerpt" => PRIVATE},
                     "candidate" => {"result" => "pass", "excerpt" => PRIVATE}}
  }.freeze

  private def assert_public_verification(record)
    result = read(record)
    content = result.fetch("content")
    assert result.fetch("limited")
    assert_check_failure(content)
    content.tap { |value| assert_equal [{"name" => "layout.png"}], value["screenshots"] }
  end

  private def assert_check_failure(content)
    assert_equal "A screen check failed", content["reason"]
    assert_equal [{"exit_code" => 1}], content["checks"]
  end

  private def assert_nested_verification(content)
    assert_equal({"result" => "fail"}, content.dig("spec_audit", "specs", 0, "mutation"))
    assert_equal "The action is clipped", content.dig("ac_audit", "clauses", 0, "reason")
    assert_equal [{"ref" => "spec/view_spec.rb:4"}], content.dig("ac_audit", "clauses", 1, "evidence")
    assert_equal "pass", content.dig("regression", "candidate", "result")
    refute_match(/private|operator_reply|excerpt|command|settings/, JSON.generate(content))
  end

  BASELINE_FAILURE = {"candidate_sha" => SHA, "failures" => 1,
                      "reason" => "ruby spec/private_spec.rb fails from a clean checkout with no mutation applied (exit 1): #{PRIVATE}"}.freeze

  private def assert_failed_baseline_preview
    baseline_result = read(journal.add("VERIFY", family: "verification", content: BASELINE_FAILURE))
    assert baseline_result.fetch("limited")
    assert_equal "An unmutated spec failed from a clean checkout", baseline_result.dig("content", "reason")
    refute_match(/private|spec\/private_spec\.rb/, JSON.generate(baseline_result))
  end
end

class ObserverArtifactFamilyTest < Minitest::Test
  include ObserverArtifactFixture

  def test_keeps_useful_content_from_each_harness_family
    HARNESS_SHAPES.each { |example| assert_harness_example(example) }
  end

  HARNESS_SHAPES = [
    ["TRIAGE", "triage_brief", :triage, %w[outcome_register why], "Help a reader find the evidence"],
    ["INVESTIGATE", "investigation_report", {"reports" => {"codebase" => {"summary" => "Existing record", "findings" => []}}}, %w[reports codebase summary], "Existing record"],
    ["PLAN", "implementation_plan", {"steps" => [{"intent" => "Read one record", "classification" => "EXTEND", "prompt" => PRIVATE}]}, ["steps", 0, "intent"], "Read one record"],
    ["PLAN", "test_plan", {"coverage" => [{"outcome_id" => "O-1", "status" => "planned", "strategy" => "Compare recorded results"}]}, ["coverage", 0, "strategy"], "Compare recorded results"],
    ["WORKTREE", "worktree_manifest", {"branch" => "codex/example", "base_sha" => SHA, "path" => "/opt/private"}, ["branch"], "codex/example"],
    ["REPRODUCE", "repro_report", {"status" => "reproduced", "steps" => ["Open the second run", "Reload the page"], "observed" => "Run selects older data", "evidence" => [{"excerpt" => PRIVATE}]}, ["steps", 0], "Open the second run"],
    ["BUILD", "build_manifest", {"steps" => ["S-1"], "checks" => [{"exit_code" => 0, "excerpt" => PRIVATE}]}, ["checks", 0, "exit_code"], 0],
    ["VERIFY", "verification", {"checks" => [{"exit_code" => 0}]}, ["checks", 0, "exit_code"], 0],
    ["BUILD", "self_review", {"reviews" => [{"findings" => [{"severity" => "nit", "reason" => "Tighten the label", "file" => "app/view.rb"}]}]}, ["reviews", 0, "findings", 0, "reason"], "Tighten the label"],
    ["PUBLISH", "publish_manifest", {"action" => "created", "pull_request" => {"number" => 12, "is_draft" => false, "url" => "https://private.example"}}, %w[pull_request is_draft], false]
  ].freeze

  private def assert_harness_example(example)
    node, family, content, keys, expected = example
    local = Journal.new(root)
    result = read(local.add(node, family: family, content: content == :triage ? triage : content), run_id: local.id)
    assert_equal expected, result.fetch("content").dig(*keys), family
    refute_includes JSON.generate(result), "private"
  end
end

class ObserverArtifactContentSafetyTest < Minitest::Test
  include ObserverArtifactFixture

  def test_rejects_malformed_and_other_content_types
    reject_invalid_json
    row = journal.add("BUILD", family: "self_review", content: {"reviews" => [{"summary" => "Text"}]}, content_type: "text/plain")
    refusal("artifact_unavailable") { read(row) }
    refusal("artifact_private") { read(journal.add("DESC-SYNC", family: "description", content: {"summary" => "Not a description preview field"})) }
    refusal("artifact_private") { read(journal.add("BUILD", family: "self_review", content: {"operator_reply" => PRIVATE})) }
  end

  private def reject_invalid_json
    ["{", "[]", "{}", "{\"summary\":\"\xFF\"}".b].each do |raw|
      row = journal.add("BUILD", family: "self_review", content: raw)
      refusal("artifact_unavailable") { read(row) }
    end
  end

  def test_scans_unescaped_credentials_before_clipping
    token = "ghp_#{'a' * 36}"
    json = JSON.generate("reviews" => [{"summary" => ("x" * 3000) + token}]).sub("ghp_", "\\u0067hp_")
    raw = journal.add("BUILD", family: "self_review", content: json)
    refusal("artifact_private") { read(raw) }
    assert_hidden_credential(token)
  end

  private def assert_hidden_credential(token)
    hidden = journal.add("BUILD", family: "self_review", content: {"reviews" => [{"summary" => "Keep this"}], "settings" => {"token" => token}})
    refusal("artifact_private") { read(hidden) }
  end

  def test_clips_a_large_preview_at_utf8_boundaries_and_rejects_oversize_blob
    summary = "A" + ("界" * 1800)
    row = journal.add("BUILD", family: "self_review", content: {"reviews" => Array.new(24) { {"summary" => summary, "findings" => [{"reason" => summary}]} }})
    assert_utf8_clipping(read(row))
    refusal("artifact_large") { read(review("a" * PrGraph::ContentScan::MAX_BYTES)) }
  end

  private def assert_utf8_clipping(result)
    assert result.fetch("limited")
    refute_empty result.dig("content", "reviews")
    assert_match(/\AA界+…\z/, result.dig("content", "reviews", 0, "summary"))
    assert_operator JSON.pretty_generate(result).bytesize, :<, 64 * 1024

  end

  def test_leaves_markup_literal_in_safe_text
    summary = "<script>test()</script> & an example"
    result = read(review(summary))
    assert_equal summary, result.dig("content", "reviews", 0, "summary")
    refute result.fetch("limited")
  end
end

class ObserverArtifactProofTest < Minitest::Test
  include ObserverArtifactFixture

  def test_verification_preview_includes_check_labels_sandi_truncation_and_triage_clauses
    journal.add("TRIAGE", family: "triage_brief", content: triage)
    result = read(journal.add("VERIFY", family: "verification", content: verification_with_proofs))
    assert_check_labels(result)
    assert_truncated_proofs(result)
    assert_public_clauses(result)
  end

  VERIFICATION_CHECKS = [
    {"label" => "bin/test", "exit_code" => 0, "excerpt" => PRIVATE},
    {"label" => "Sandi ratchet", "exit_code" => 0, "sandi" => {"exit_code" => 0, "raw_offenses" => 326, "baseline_limit" => 326, "rule4_files" => 7}}
  ].freeze

  private def verification_with_proofs
    proofs = Array.new(30) { |i| {"ref" => "tests/example_test.rb:#{i + 1}", "exit_code" => 1, "excerpt" => PRIVATE} }
    {"candidate_sha" => SHA, "failures" => 0, "checks" => VERIFICATION_CHECKS, "mutation_proofs" => proofs,
     "ac_audit" => {"clauses" => [{"clause_id" => "show-record", "verdict" => "met"}]}}
  end

  private def assert_check_labels(result)
    assert_equal "bin/test", result.dig("content", "checks", 0, "label")
    assert_equal 326, result.dig("content", "checks", 1, "sandi", "raw_offenses")
  end

  private def assert_truncated_proofs(result)
    assert_equal 24, result.dig("content", "mutation_proofs").length
    assert_equal "tests/example_test.rb:1", result.dig("content", "mutation_proofs", 0, "ref")
    assert_equal({"mutation_proofs" => 30}, result.fetch("truncated"))
  end

  private def assert_public_clauses(result)
    assert_equal({"show-record" => "The result is visible", "hide-inputs" => "Private inputs stay hidden"}, result.fetch("clause_statements"))
    refute_includes JSON.generate(result), PRIVATE
  end
end
