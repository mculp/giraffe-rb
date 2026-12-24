# frozen_string_literal: true

require_relative "support/harness_fixture"

# The risk assessment and the implementation note as nodes of a real run, right before DONE.
class PostPublicationNodesTest < Minitest::Test
  include HarnessFixture
  STORE = 'note = JSON.parse($stdin.read); File.write(ARGV[0], JSON.generate(note)); puts JSON.generate(ref: "note-1")'
  AREAS = %w[reach reversibility data security proof].to_h { |area| [area, {"level" => "low", "reason" => "One line."}] }.freeze
  RISK = {"questions" => [], "verdict" => "A wrong greeting at worst.", "areas" => AREAS, "verify_first" => [{"ref" => "app.rb:1", "reason" => "The text"}]}.freeze
  NOTE = {"questions" => [], "title" => "Greeting text", "summary" => "Prints the greeting.", "follow_ups" => [],
          "decisions" => [{"decision" => "Kept puts.", "reason" => "The ticket asks for nothing else.", "ref" => "app.rb:1"}]}.freeze
  RiskNote = Data.define(:posts, :failure) do
    def post(**fields)
      raise PrGraph::CommandRunner::CommandError, failure if failure
      {"comment_id" => posts.push(fields).length, "label" => "pr-risk:#{fields[:level]}"}
    end
  end

  def test_a_delivered_run_rates_the_pull_request_and_keeps_a_note
    run = deliver
    assert_equal ["delivered", ["low"]], [run.state["status"], risk_note.posts.map { |post| post[:level] }]
    assert_equal "ENG-1: Greeting text", JSON.parse(File.read(notes))["title"].sub(/\A[^:]+/, "ENG-1")
    assert_equal ["Risk: low. A wrong greeting at worst.", "Noted: #{run.state.dig('ticket', 'id')}: Greeting text (note-1)"], results(run)
  end

  def test_a_risk_comment_github_refuses_is_a_warning_and_the_run_is_still_delivered
    run = deliver(failure: "HTTP 403")
    assert_equal ["delivered", ["HTTP 403"]], [run.state["status"], progress(run)["w-risk"]["warnings"]]
    assert_path_exists notes
  end

  def test_a_note_needs_a_store_before_the_workflow_is_accepted
    error = assert_raises(Giraffe::Workflows::Invalid) { start(workflow: {"finish" => "DONE", "nodes" => [workflow_node("notes", before: "DONE")]}) }
    assert_match(/context_writer/, error.message)
  end

  private

  attr_reader :risk_note

  def notes = File.join(tmp, "note.json")
  def progress(run) = Giraffe::Run.load(run.path).state.dig("runtime", "workflow_progress")
  def results(run) = progress(run).values_at("w-risk", "w-notes").map { |record| record["result"] }

  def deliver(failure: nil)
    note = @risk_note = RiskNote.new(posts: [], failure: failure)
    @github = PostGitHub.new.tap { |double| double.define_singleton_method(:risk_note) { note } }
    data = post_publication_script.merge("risk" => [RISK], "context_note" => [NOTE])
    delivery_run.tap { |run| execute(run, data: data, feedback: CleanFeedback.new) }
  end

  def delivery_run
    nodes = %w[risk notes].map { |kind| workflow_node(kind, before: "DONE") }
    start(workflow: {"finish" => "DONE", "nodes" => nodes}, context_writer: {"type" => "command", "argv" => [RbConfig.ruby, "-rjson", "-e", STORE, notes]})
  end
end
