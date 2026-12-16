# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "tmpdir"
require_relative "../lib/giraffe/observer"

class ObserverArtifactTest < Minitest::Test
  Reader = Giraffe::Observer::Artifact
  SHA = "a" * 40
  PRIVATE = "private fixture data"

  # Write contract journals directly, without starting a harness, creating a
  # worktree or opening a configured backend.
  class Journal
    attr_reader :id, :directory
    WAKE_KINDS = {"ci_result" => "ci", "bot_feedback" => "bot", "browser_review" => "review_app"}.freeze

    def initialize(root)
      @id = SecureRandom.uuid
      @directory = Dir.mktmpdir("restored-", root)
      @path = File.join(directory, "run.jsonl")
      @artifacts = File.join(directory, "run.artifacts.jsonl")
      @events = PrGraph::EventLog.new
      @log = PrGraph::ArtifactLog.new
      @iterations = Hash.new(0)
      write_state
      emit("e" => "run_start", "ticket" => "DEMO-1", "entry" => "ticket")
    end

    def add(node, family, content, content_type: "application/json")
      attempt = SecureRandom.uuid
      iteration = @iterations[node] += 1
      event = {"e" => "node", "node" => node, "attempt_id" => attempt, "iteration" => iteration}
      emit(event.merge("phase" => "start"))
      wake = register_wake(node, attempt, WAKE_KINDS[family]) if WAKE_KINDS.key?(family)
      record = @log.store(@artifacts, **identity, execution_path: @path,
                          metadata: metadata(node, family, attempt, content_type).merge("wake_id" => wake),
                          content: content.is_a?(String) ? content : JSON.generate(content))
      emit(event.merge("phase" => "done"))
      record
    end

    def supersede(newer, older)
      payload = {"e" => "link", "link_id" => SecureRandom.uuid, "relation" => "supersedes", "reason" => "Corrected evidence",
                 "from_artifact_id" => newer.fetch("artifact_id"), "to_artifact_id" => older.fetch("artifact_id")}
      @log.emit(@artifacts, **identity, execution_path: @path, payload: payload)
    end

    def blob(record) = File.join(directory, record.fetch("content_ref"))

    private

    def identity = {run_id: id, session: "giraffe-#{id}"}

    def emit(payload) = @events.emit(@path, **identity, payload: payload)

    def register_wake(node, attempt, kind)
      wake = SecureRandom.uuid
      %w[registered armed fired].each do |state|
        emit("e" => "wake", "node" => node, "attempt_id" => attempt, "kind" => kind, "wake_id" => wake, "state" => state)
      end
      wake
    end

    def write_state
      state = {"version" => 1, "run_id" => id, "session" => identity.fetch(:session), "status" => "paused",
               "ticket" => {"id" => "DEMO-1", "title" => "Example"}, "revision" => 1, "created_at" => Time.now.utc.iso8601,
               "config" => {"store" => "mirrored", "backend" => "sqlite", "database" => File.join(directory, "absent.sqlite")}}
      File.write(File.join(directory, "run.state.jsonl"), JSON.generate(state) + "\n")
    end

    def metadata(node, family, attempt, content_type)
      {"family" => family, "node" => node, "attempt_id" => attempt, "producer" => "fixture", "input_sha" => SHA,
       "candidate_sha" => SHA, "content_type" => content_type, "perspective" => "automated_check",
       "wake_id" => nil, "covered_outcomes" => ["O-1"]}
    end
  end

  def setup
    @root = Dir.mktmpdir
    @journal = Journal.new(@root)
    @reader = Reader.new(@root)
  end

  def teardown = FileUtils.remove_entry(@root)

  def read(record, run_id: @journal.id) = @reader.read(run_id, artifact_id: record.fetch("artifact_id"))

  def refusal(code, &block)
    error = assert_raises(Reader::Unavailable, &block)
    assert_equal code, error.message
    assert_nil error.cause
  end

  def review(summary)
    @journal.add("BUILD", "self_review", {"reviews" => [{"summary" => summary}]})
  end

  def test_the_directory_cli_takes_only_the_selected_ids
    record = review("Review from a restored run")
    command = [RbConfig.ruby, File.expand_path("../bin/giraffe", __dir__), "artifact",
               @journal.id, record.fetch("artifact_id"), "--runs-dir", @root]
    out, err, process = Open3.capture3(*command)
    assert process.success?, err
    assert_equal read(record), JSON.parse(out)
    [["--after", "1"], ["extra"], ["--config", "/other"]].each do |args|
      out, err, process = Open3.capture3(*command, *args)
      refute process.success?
      assert_empty out
      refute_includes err, @root
    end
  end

  def test_returns_the_requested_previous_attempt_and_preserves_the_journal
    first = review("First complete review")
    second = review("Second complete review")
    @journal.supersede(second, first)
    before = Dir.glob(File.join(@root, "**", "*")).to_h { |path| [path, [File.size(path), File.mtime(path)]] }

    result = read(first)

    expected = first.slice("run_id", "artifact_id", "family", "content_sha256", "content_bytes")
                    .merge("schema_version" => 1, "content" => {"reviews" => [{"summary" => "First complete review"}]}, "limited" => false)
    assert_equal expected, result
    assert_equal "Second complete review", read(second).dig("content", "reviews", 0, "summary")
    after = Dir.glob(File.join(@root, "**", "*")).to_h { |path| [path, [File.size(path), File.mtime(path)]] }
    assert_equal before, after
    refute File.exist?(File.join(@journal.directory, "absent.sqlite"))
  end

  def test_delivery_artifact_previews_show_gate_evidence_and_withhold_raw_content
    shapes = [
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
    ]
    shapes.each do |node, family, allowed, hidden|
      source = allowed.merge(hidden).merge("candidate_sha" => SHA)
      preview = read(@journal.add(node, family, source))
      assert_equal allowed.merge("candidate_sha" => SHA), preview.fetch("content"), family
      assert preview["limited"], family
    end
  end

  def test_requires_exact_ids_and_run_membership_even_if_blob_exists_in_both
    record = review("Only belongs to the first run")
    other = Journal.new(@root)
    FileUtils.mkdir_p(File.dirname(other.blob(record)))
    FileUtils.cp(@journal.blob(record), other.blob(record))
    refusal("artifact_unavailable") { read(record, run_id: other.id) }
    refusal("artifact_unavailable") { read(record, run_id: "../outside") }
    refusal("artifact_unavailable") { @reader.read(@journal.id, artifact_id: nil) }
    refusal("artifact_unavailable") { @reader.read(@journal.id, artifact_id: SecureRandom.uuid) }

    FileUtils.cp_r(@journal.directory, File.join(@root, "duplicate"))
    refusal("artifact_unavailable") { read(record) }
  end

  def test_rejects_same_length_tamper_and_unsafe_file_types
    record = review("original")
    blob = @journal.blob(record)
    original = File.binread(blob)
    File.binwrite(blob, original.sub("original", "tampered"))
    refusal("artifact_unavailable") { read(record) }

    outside = File.join(@root, "copied-blob")
    File.binwrite(outside, original)
    File.unlink(blob)
    File.link(outside, blob)
    refusal("artifact_unavailable") { read(record) }
    File.unlink(blob)
    File.symlink(outside, blob)
    refusal("artifact_unavailable") { read(record) }
    File.unlink(blob)
    File.mkfifo(blob)
    refusal("artifact_unavailable") { read(record) }
  end

  def test_checks_the_digest_again_if_the_blob_changes_after_replay
    record = review("original")
    reader = Class.new(Reader) do
      private

      def recorded_artifact(run, artifact_id:)
        super.tap do |row|
          path = File.join(run.directory, row.fetch("content_ref"))
          File.binwrite(path, File.binread(path).sub("original", "tampered"))
        end
      end
    end.new(@root)

    refusal("artifact_unavailable") { reader.read(@journal.id, artifact_id: record.fetch("artifact_id")) }
  end

  def test_rejects_symlinked_blob_directory_and_escaped_record_reference
    record = review("Original")
    directory = File.dirname(@journal.blob(record))
    outside = File.join(@root, "linked-artifacts")
    File.rename(directory, outside)
    File.symlink(outside, directory)
    refusal("artifact_unavailable") { read(record) }
    File.unlink(directory)
    File.rename(outside, directory)

    log = File.join(@journal.directory, "run.artifacts.jsonl")
    row = record.merge("content_ref" => "../outside.artifacts/#{record.fetch('artifact_id')}.blob")
    File.write(log, JSON.generate(row) + "\n")
    refusal("artifact_unavailable") { read(record) }
  end

  def test_allows_nested_reasoning_and_omits_private_values_and_mistyped_shapes
    record = @journal.add("VERIFY", "verification", {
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
    })

    result = read(record)
    content = result.fetch("content")
    assert result.fetch("limited")
    assert_equal "A screen check failed", content["reason"]
    assert_equal [{"exit_code" => 1}], content["checks"]
    assert_equal [{"name" => "layout.png"}], content["screenshots"]
    assert_equal({"result" => "fail"}, content.dig("spec_audit", "specs", 0, "mutation"))
    assert_equal "The action is clipped", content.dig("ac_audit", "clauses", 0, "reason")
    assert_equal [{"ref" => "spec/view_spec.rb:4"}], content.dig("ac_audit", "clauses", 1, "evidence")
    assert_equal "pass", content.dig("regression", "candidate", "result")
    refute_match(/private|operator_reply|excerpt|command|settings/, JSON.generate(content))

    baseline = @journal.add("VERIFY", "verification", {
      "candidate_sha" => SHA, "failures" => 1,
      "reason" => "ruby spec/private_spec.rb fails from a clean checkout with no mutation applied (exit 1): #{PRIVATE}"
    })
    baseline_result = read(baseline)
    assert baseline_result.fetch("limited")
    assert_equal "An unmutated spec failed from a clean checkout", baseline_result.dig("content", "reason")
    refute_match(/private|spec\/private_spec\.rb/, JSON.generate(baseline_result))
  end

  def test_keeps_useful_content_from_each_harness_family
    fixtures = [
      ["TRIAGE", "triage_brief", triage, %w[outcome_register why], "Help a reader find the evidence"],
      ["INVESTIGATE", "investigation_report", {"reports" => {"codebase" => {"summary" => "Existing record", "findings" => []}}}, %w[reports codebase summary], "Existing record"],
      ["PLAN", "implementation_plan", {"steps" => [{"intent" => "Read one record", "classification" => "EXTEND", "prompt" => PRIVATE}]}, ["steps", 0, "intent"], "Read one record"],
      ["PLAN", "test_plan", {"coverage" => [{"outcome_id" => "O-1", "status" => "planned", "strategy" => "Compare recorded results"}]}, ["coverage", 0, "strategy"], "Compare recorded results"],
      ["WORKTREE", "worktree_manifest", {"branch" => "codex/example", "base_sha" => SHA, "path" => "/opt/private"}, ["branch"], "codex/example"],
      ["REPRODUCE", "repro_report", {"status" => "reproduced", "steps" => ["Open the second run", "Reload the page"], "observed" => "Run selects older data", "evidence" => [{"excerpt" => PRIVATE}]}, ["steps", 0], "Open the second run"],
      ["BUILD", "build_manifest", {"steps" => ["S-1"], "checks" => [{"exit_code" => 0, "excerpt" => PRIVATE}]}, ["checks", 0, "exit_code"], 0],
      ["VERIFY", "verification", {"checks" => [{"exit_code" => 0}]}, ["checks", 0, "exit_code"], 0],
      ["BUILD", "self_review", {"reviews" => [{"findings" => [{"severity" => "nit", "reason" => "Tighten the label", "file" => "app/view.rb"}]}]}, ["reviews", 0, "findings", 0, "reason"], "Tighten the label"],
      ["PUBLISH", "publish_manifest", {"action" => "created", "pull_request" => {"number" => 12, "is_draft" => false, "url" => "https://private.example"}}, %w[pull_request is_draft], false]
    ]
    fixtures.each do |node, family, content, keys, expected|
      local = Journal.new(@root)
      result = read(local.add(node, family, content), run_id: local.id)
      assert_equal expected, result.fetch("content").dig(*keys), family
      refute_includes JSON.generate(result), "private"
    end
  end

  def test_rejects_malformed_and_other_content_types
    ["{", "[]", "{}", "{\"summary\":\"\xFF\"}".b].each do |raw|
      row = @journal.add("BUILD", "self_review", raw)
      refusal("artifact_unavailable") { read(row) }
    end
    row = @journal.add("BUILD", "self_review", {"reviews" => [{"summary" => "Text"}]}, content_type: "text/plain")
    refusal("artifact_unavailable") { read(row) }
    refusal("artifact_private") { read(@journal.add("DESC-SYNC", "description", {"summary" => "Not a description preview field"})) }
    refusal("artifact_private") { read(@journal.add("BUILD", "self_review", {"operator_reply" => PRIVATE})) }
  end

  def test_scans_unescaped_credentials_before_clipping
    token = "ghp_#{'a' * 36}"
    json = JSON.generate("reviews" => [{"summary" => ("x" * 3000) + token}]).sub("ghp_", "\\u0067hp_")
    raw = @journal.add("BUILD", "self_review", json)
    refusal("artifact_private") { read(raw) }
    hidden = @journal.add("BUILD", "self_review", {"reviews" => [{"summary" => "Keep this"}], "settings" => {"token" => token}})
    refusal("artifact_private") { read(hidden) }
  end

  def test_clips_a_large_preview_at_utf8_boundaries_and_rejects_oversize_blob
    summary = "A" + ("界" * 1800)
    row = @journal.add("BUILD", "self_review", {"reviews" => Array.new(24) { {"summary" => summary, "findings" => [{"reason" => summary}]} }})
    result = read(row)
    assert result.fetch("limited")
    refute_empty result.dig("content", "reviews")
    assert_match(/\AA界+…\z/, result.dig("content", "reviews", 0, "summary"))
    assert_operator JSON.pretty_generate(result).bytesize, :<, 64 * 1024

    big = review("a" * PrGraph::ContentScan::MAX_BYTES)
    refusal("artifact_large") { read(big) }
  end

  def test_leaves_markup_literal_in_safe_text
    summary = "<script>test()</script> & an example"
    result = read(review(summary))
    assert_equal summary, result.dig("content", "reviews", 0, "summary")
    refute result.fetch("limited")
  end

  def test_verification_preview_includes_check_labels_sandi_truncation_and_triage_clauses
    @journal.add("TRIAGE", "triage_brief", triage)
    proofs = Array.new(30) { |i| {"ref" => "tests/example_test.rb:#{i + 1}", "exit_code" => 1, "excerpt" => PRIVATE} }
    record = @journal.add("VERIFY", "verification", {
      "candidate_sha" => SHA, "failures" => 0,
      "checks" => [
        {"label" => "bin/test", "exit_code" => 0, "excerpt" => PRIVATE},
        {"label" => "Sandi ratchet", "exit_code" => 0, "sandi" => {"exit_code" => 0, "raw_offenses" => 326, "baseline_limit" => 326, "rule4_files" => 7}}
      ],
      "mutation_proofs" => proofs,
      "ac_audit" => {"clauses" => [{"clause_id" => "show-record", "verdict" => "met"}]}
    })
    result = read(record)
    assert_equal "bin/test", result.dig("content", "checks", 0, "label")
    assert_equal 326, result.dig("content", "checks", 1, "sandi", "raw_offenses")
    assert_equal 24, result.dig("content", "mutation_proofs").length
    assert_equal "tests/example_test.rb:1", result.dig("content", "mutation_proofs", 0, "ref")
    assert_equal({"mutation_proofs" => 30}, result.fetch("truncated"))
    assert_equal({"show-record" => "The result is visible", "hide-inputs" => "Private inputs stay hidden"}, result.fetch("clause_statements"))
    refute_includes JSON.generate(result), PRIVATE
  end

  def triage
    {
      "summary" => "Show recorded evidence", "ui" => true, "bug" => false, "questions" => [],
      "ticket" => {"id" => "DEMO-1", "title" => "Example", "description" => PRIVATE},
      "outcome_register" => {
        "why" => "Help a reader find the evidence",
        "actors" => [{"id" => "reader", "situation" => "A reader needs to understand a result"}],
        "positive_postconditions" => [{"id" => "show-record", "statement" => "The result is visible"}],
        "negative_face" => [{"id" => "hide-inputs", "statement" => "Private inputs stay hidden"}],
        "declared_gaps" => []
      }
    }
  end
end
