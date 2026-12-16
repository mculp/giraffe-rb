# frozen_string_literal: true

module ObserverArtifactFixture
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
      prepare_paths(root)
      prepare_logs
      write_state
      emit("e" => "run_start", "ticket" => "DEMO-1", "entry" => "ticket")
    end

    private def prepare_paths(root)
      @directory = Dir.mktmpdir("restored-", root)
      @path = File.join(directory, "run.jsonl")
      @artifacts = File.join(directory, "run.artifacts.jsonl")
    end

    private def prepare_logs
      @events = PrGraph::EventLog.new
      @log = PrGraph::ArtifactLog.new
      @iterations = Hash.new(0)
    end

    def add(node, family:, content:, content_type: "application/json")
      event = attempt_event(node)
      emit(event.merge("phase" => "start"))
      record = store_record(event, family: family, content: content, content_type: content_type)
      emit(event.merge("phase" => "done"))
      record
    end

    def supersede(newer, older:)
      payload = {"e" => "link", "link_id" => SecureRandom.uuid, "relation" => "supersedes", "reason" => "Corrected evidence",
                 "from_artifact_id" => newer.fetch("artifact_id"), "to_artifact_id" => older.fetch("artifact_id")}
      log.emit(artifacts, **identity, execution_path: path, payload: payload)
    end

    def blob(record) = File.join(directory, record.fetch("content_ref"))

    private

    def attempt_event(node)
      {"e" => "node", "node" => node, "attempt_id" => SecureRandom.uuid, "iteration" => iterations[node] += 1}
    end

    def store_record(event, family:, content:, content_type:)
      node, attempt = event.values_at("node", "attempt_id")
      wake = register_wake(node, attempt: attempt, kind: WAKE_KINDS[family]) if WAKE_KINDS.key?(family)
      log.store(artifacts, **identity, execution_path: path,
                metadata: metadata(node, family: family, attempt: attempt, content_type: content_type).merge("wake_id" => wake),
                content: content.is_a?(String) ? content : JSON.generate(content))
    end

    def identity = {run_id: id, session: "giraffe-#{id}"}

    def emit(payload) = events.emit(path, **identity, payload: payload)

    def register_wake(node, attempt:, kind:)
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

    def metadata(node, family:, attempt:, content_type:)
      {"family" => family, "node" => node, "attempt_id" => attempt, "producer" => "fixture", "input_sha" => SHA,
       "candidate_sha" => SHA, "content_type" => content_type, "perspective" => "automated_check",
       "wake_id" => nil, "covered_outcomes" => ["O-1"]}
    end

    attr_reader :artifacts, :events, :iterations, :log, :path
  end

  def setup
    @root = Dir.mktmpdir
    @journal = Journal.new(root)
    @reader = Reader.new(root)
  end

  def teardown = FileUtils.remove_entry(root)

  private def read(record, run_id: journal.id) = reader.read(run_id, artifact_id: record.fetch("artifact_id"))

  private def refusal(code, &block)
    error = assert_raises(Reader::Unavailable, &block)
    assert_equal code, error.message
    assert_nil error.cause
  end

  private def review(summary)
    journal.add("BUILD", family: "self_review", content: {"reviews" => [{"summary" => summary}]})
  end

  TRIAGE = {
    "summary" => "Show recorded evidence", "ui" => true, "bug" => false, "questions" => [],
    "ticket" => {"id" => "DEMO-1", "title" => "Example", "description" => PRIVATE},
    "outcome_register" => {
      "why" => "Help a reader find the evidence",
      "actors" => [{"id" => "reader", "situation" => "A reader needs to understand a result"}],
      "positive_postconditions" => [{"id" => "show-record", "statement" => "The result is visible"}],
      "negative_face" => [{"id" => "hide-inputs", "statement" => "Private inputs stay hidden"}],
      "declared_gaps" => []
    }
  }.freeze

  private def triage = TRIAGE

  private

  attr_reader :journal, :reader, :root
end
