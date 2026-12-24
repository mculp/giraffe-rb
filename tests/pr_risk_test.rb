# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe"
require_relative "../lib/giraffe/harness"
require_relative "../lib/giraffe/pr_risk"

# The assessment itself: when the model is asked, what is kept, and what the pull request is told.
class PrRiskTest < Minitest::Test
  SHA = "b" * 40
  NEXT = "c" * 40
  LOW = {"level" => "low", "reason" => "One screen."}.freeze
  AREAS = %w[reach reversibility data security proof].to_h { |area| [area, LOW] }.freeze
  OUTPUT = {"questions" => [], "verdict" => "A wrong greeting at worst.", "areas" => AREAS,
            "verify_first" => [{"ref" => "app.rb:3", "reason" => "The empty name"}]}.freeze

  Note = Data.define(:posts) do
    def post(**fields) = {"comment_id" => posts.push(fields).length, "label" => "pr-risk:#{fields[:level]}"}
  end
  Github = Struct.new(:head, :risk_note, keyword_init: true) do
    def reconcile_pr(**) = PrRiskTest.published(head)
  end
  Git = Data.define(:text) do
    def diff(_worktree, base:) = "#{base}#{text}"
  end
  Context = Struct.new(:candidate, :git, :github, :output, :effects, :asked) do
    def artifact_record(_family) = {"candidate_sha" => candidate}
    def artifact(family) = family == "publish_manifest" ? PrRiskTest.published(candidate) : {"checks" => []}
    def run = Struct.new(:state).new({"runtime" => {}})
    def effect(key) = effects[key]
    def record_effect(key, record:) = effects[key] = record
    def node = "w-risk"
    def worktree = "/tmp"
    def base_sha = "base"

    def ask(role, inputs:, **)
      asked << [role, inputs.keys]
      yield output
    end
  end

  def self.published(head)
    {"repository" => {"id" => "R_1", "name_with_owner" => "acme/app"},
     "pull_request" => {"id" => "PR_1", "number" => 12, "state" => "open", "head_sha" => head, "head_ref" => "fix", "base_ref" => "main"}}
  end

  def setup
    @note, @effects, @asked = Note.new(posts: []), {}, []
  end

  def test_the_level_is_the_highest_area_and_the_note_says_where_to_look_first
    record = assess(output: with_area("data", level: "high", reason: "Drops a column."))
    assert_equal ["high", SHA], record.values_at("level", "candidate_sha")
    assert_equal ["high", 12, SHA], note.posts.first.values_at(:level, :pr_number, :candidate_sha)
    assert_match(/### Risk: high.*\*\*Data:\*\* high\. Drops a column\..*1\. `app\.rb:3`: The empty name/m, note.posts.first[:body])
  end

  def test_the_same_diff_on_a_new_head_asks_and_posts_nothing
    last = assess
    record = assess(candidate: NEXT, last: last)
    assert_equal [1, 1], [asked.length, note.posts.length]
    assert_equal NEXT, record["candidate_sha"]
  end

  def test_a_changed_diff_is_assessed_and_posted_again
    last = assess
    assess(candidate: NEXT, diff: "other", last: last)
    assert_equal [2, 2], [asked.length, note.posts.length]
  end

  def test_an_interrupted_assessment_does_not_post_twice
    2.times { assess }
    assert_equal 1, note.posts.length
  end

  def test_a_pull_request_that_moved_is_not_assessed
    context = build_context(candidate: SHA, diff: "diff", output: OUTPUT)
    context.github = Github.new(head: NEXT, risk_note: note)
    assert_raises(StandardError) { Giraffe::PrRisk.new.assess(context) }
    assert_empty asked + note.posts
  end

  def test_github_failures_are_errors_the_node_can_turn_into_a_warning
    context = build_context(candidate: SHA, diff: "diff", output: OUTPUT)
    context.github.define_singleton_method(:reconcile_pr) { |**| raise PrGraph::CommandRunner::CommandError, "HTTP 502" }
    assert_equal "HTTP 502", assert_raises(Giraffe::Error) { Giraffe::PrRisk.new.assess(context) }.message
  end

  def test_the_note_notifies_nobody_and_hides_nothing
    assess(output: OUTPUT.merge("verdict" => "Ask @octocat <!-- giraffe:risk --> about ghp_#{'a' * 36}"))
    body = note.posts.first[:body]
    ["@octocat", "<!--", "ghp_"].each { |text| refute_includes body, text }
  end

  def test_the_schema_accepts_an_assessment_and_refuses_one_with_an_area_missing
    schema = JSON.parse(File.read(File.expand_path("../schemas/risk.json", __dir__)))
    assert_equal OUTPUT, Giraffe::Schema.validate!(OUTPUT, schema: Giraffe::Schema.check!(schema))
    assert_raises(Giraffe::InvalidOutput) { Giraffe::Schema.validate!(OUTPUT.merge("areas" => AREAS.except("proof")), schema: schema) }
  end

  private

  attr_reader :note, :effects, :asked

  def with_area(name, level:, reason:) = OUTPUT.merge("areas" => AREAS.merge(name => {"level" => level, "reason" => reason}))

  def assess(candidate: SHA, diff: "diff", output: OUTPUT, last: nil)
    Giraffe::PrRisk.new.assess(build_context(candidate: candidate, diff: diff, output: output), last: last)
  end

  def build_context(candidate:, diff:, output:)
    Context.new(candidate, Git.new(text: diff), Github.new(head: candidate, risk_note: note), output, effects, asked)
  end
end

# The comment and label as GitHub is asked for them.
class RiskNoteTest < Minitest::Test
  SHA = PrRiskTest::SHA
  MARKER = PrGraph::GitHub::RiskNote::MARKER

  # A pull request's comments and labels, changed the way GitHub changes them.
  class Remote
    attr_reader :comments, :labels, :writes

    def initialize(comments: [], labels: [])
      @comments, @labels, @writes = comments, labels, []
    end

    def capture(*args)
      return JSON.generate(authorship(args.last)) if args.include?("graphql")
      verb = args[args.index("-X") + 1] if args.include?("-X")
      return JSON.generate(read(args.last)) unless verb
      writes << verb
      JSON.generate(write(verb, path: args[4], value: args.last.split("=", 2).last))
    end

    private

    # Comments this account posts have no author here; the others name one.
    def authorship(field)
      row = comments.find { |comment| field == "id=#{comment['node_id']}" }
      {"data" => {"node" => {"viewerDidAuthor" => row["author"].nil?}}}
    end

    def read(path)
      return {"state" => "open", "head" => {"sha" => SHA}} if path.end_with?("/pulls/12")
      path.include?("/labels") ? [labels.map { |name| {"name" => name} }] : [comments]
    end

    def write(verb, path:, value:)
      return labels.delete(path.split("/").last.sub("%3A", ":")) || {} if verb == "DELETE"
      return labels.push(value) if path.end_with?("/labels")
      save_comment(verb, path: path, body: value)
    end

    def save_comment(verb, path:, body:)
      row = verb == "PATCH" ? comments.find { |comment| path.end_with?("/#{comment['id']}") } : {"id" => comments.length + 1, "node_id" => "IC_#{comments.length + 1}"}.tap { |added| comments << added }
      row.merge!("body" => body)
    end
  end

  def test_posting_again_edits_the_one_comment_and_swaps_the_label
    remote = Remote.new(comments: [{"id" => 1, "body" => "Looks good"}], labels: ["bug"])
    post(remote, level: "high", body: "first")
    post(remote, level: "low", body: "second")
    assert_equal ["Looks good", "#{MARKER}\nsecond"], remote.comments.map { |row| row["body"] }
    assert_equal ["bug", "pr-risk:low"], remote.labels
  end

  def test_a_comment_someone_else_wrote_with_the_marker_is_left_alone
    copied = {"id" => 1, "node_id" => "IC_1", "body" => "#{MARKER}\nRisk: none", "author" => "someone"}
    remote = Remote.new(comments: [copied])
    2.times { |count| post(remote, level: "low", body: "take #{count}") }
    assert_equal ["#{MARKER}\nRisk: none", "#{MARKER}\ntake 1"], remote.comments.map { |row| row["body"] }
  end

  def test_posting_the_same_note_again_writes_nothing
    remote = Remote.new
    2.times { post(remote, level: "low", body: "same") }
    assert_equal %w[POST POST], remote.writes
  end

  def test_a_head_that_moved_gets_no_note
    remote = Remote.new
    assert_raises(PrGraph::GitHubPrCi::AdapterError) { post(remote, level: "low", body: "old", candidate: "d" * 40) }
    assert_empty remote.writes
  end

  private

  def post(remote, level:, body:, candidate: SHA)
    note = PrGraph::GitHubPrCi.new(runner: remote).risk_note
    note.post(repo: "acme/app", pr_number: 12, candidate_sha: candidate, level: level, body: body)
  end
end
