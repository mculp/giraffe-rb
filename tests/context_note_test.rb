# frozen_string_literal: true

require "json"
require "minitest/autorun"
require "rbconfig"
require "tmpdir"
require_relative "../lib/giraffe"
require_relative "../lib/giraffe/harness"
require_relative "../lib/giraffe/context_note"

# The note a run writes, sent through a real command so that what a store receives is what is checked.
class ContextNoteTest < Minitest::Test
  SHA = "b" * 40
  NEXT = "c" * 40
  OUTPUT = {"questions" => [], "title" => "Greeting falls back to a default name", "summary" => "Greeter#call uses a default.",
            "decisions" => [{"decision" => "Blank counts as missing.", "reason" => "The ticket says so.", "ref" => "app.rb:3"}],
            "follow_ups" => ["Other locales are unchanged."]}.freeze
  STORE = 'File.open(ARGV[0], "a") { |f| f.puts($stdin.read) }; puts JSON.generate(ref: "note-1")'

  Run = Data.define(:state, :config)
  Github = Data.define(:head) do
    def reconcile_pr(**) = ContextNoteTest.published(head)
  end
  Git = Data.define(:text) do
    def diff(_worktree, base:) = "#{base}#{text}"
  end
  Context = Struct.new(:candidate, :git, :run, :output, :effects, :asked) do
    def artifact_record(_family) = {"candidate_sha" => candidate}
    def artifact(family) = family == "publish_manifest" ? ContextNoteTest.published(candidate) : {"family" => family}
    def github = Github.new(head: candidate)
    def effect(key) = effects[key]
    def record_effect(key, record:) = effects[key] = record
    def node = "w-context"
    def worktree = Dir.tmpdir
    def base_sha = "base"

    def ask(role, inputs:, **)
      asked << [role, *inputs.keys]
      yield output
    end
  end

  def self.published(head)
    {"repository" => {"id" => "R_1", "name_with_owner" => "acme/app"},
     "pull_request" => {"id" => "PR_1", "number" => 12, "url" => "https://github.test/acme/app/pull/12", "state" => "open", "head_sha" => head,
                        "head_ref" => "fix", "base_ref" => "main"}}
  end

  def setup
    @directory, @effects, @asked = Dir.mktmpdir("context-note-"), {}, []
  end

  def teardown = FileUtils.remove_entry(directory)

  def test_the_note_carries_the_decisions_and_where_they_came_from
    record = write
    assert_equal({"ref" => "note-1"}, record["written"])
    assert_equal ["acme/app#12", "ENG-1: Greeting falls back to a default name"], sent.first.values_at("key", "title")
    assert_match(/## Decisions\n\n- Blank counts as missing\. The ticket says so\. \(`app\.rb:3`\).*pull\/12/m, sent.first["body"])
    assert_equal %w[context_note diff plan test_plan], asked.first
  end

  def test_the_same_diff_on_a_new_head_writes_nothing_and_another_diff_writes_the_same_key
    last = write
    assert_equal NEXT, write(candidate: NEXT, last: last)["candidate_sha"]
    assert_equal 1, sent.length
    write(candidate: NEXT, diff: "other", last: last)
    assert_equal ["acme/app#12"] * 2, sent.map { |note| note["key"] }
  end

  def test_a_secret_never_reaches_the_store
    write(output: OUTPUT.merge("summary" => "Token ghp_#{'a' * 36}"))
    refute_includes JSON.generate(sent), "ghp_"
  end

  def test_the_schema_accepts_a_note
    schema = JSON.parse(File.read(File.expand_path("../schemas/context_note.json", __dir__)))
    assert_equal OUTPUT, Giraffe::Schema.validate!(OUTPUT, schema: Giraffe::Schema.check!(schema))
  end

  private

  attr_reader :directory, :effects, :asked

  def log = File.join(directory, "notes.jsonl")
  def sent = File.readlines(log).map { |line| JSON.parse(line) }

  def write(candidate: SHA, diff: "diff", output: OUTPUT, last: nil)
    context = Context.new(candidate, Git.new(text: diff), note_run, output, effects, asked)
    Giraffe::ContextNote.new.write(context, last: last)
  end

  def note_run
    writer = {"type" => "command", "argv" => [RbConfig.ruby, "-rjson", "-e", STORE, log]}
    Run.new(state: {"runtime" => {}, "ticket" => {"id" => "ENG-1", "url" => "https://linear.test/ENG-1"}}, config: {"context_writer" => writer})
  end
end

class ContextWritersTest < Minitest::Test
  CONTEXT = "+acme/knowledge"
  NOTE = Giraffe::ContextWriters::Note.new(key: "acme/app#12", title: "ENG-1: Greeting", body: "first\n", metadata: {"pr" => 12})
  VARIABLES = %w[PR_GRAPH_TEMPER_BIN FAKE_TEMPER_CONTEXT FAKE_TEMPER_LOG].freeze

  def setup
    @directory, @before = Dir.mktmpdir("context-writer-"), ENV.slice(*VARIABLES)
    File.write(project, JSON.generate("context" => CONTEXT, "rows" => []))
    ENV.update("PR_GRAPH_TEMPER_BIN" => File.expand_path("../evals/fixtures/fake_temper.rb", __dir__),
               "FAKE_TEMPER_CONTEXT" => project, "FAKE_TEMPER_LOG" => File.join(directory, "calls.log"))
  end

  def teardown
    VARIABLES.each { |name| ENV[name] = before[name] }
    FileUtils.remove_entry(directory)
  end

  def test_temper_keeps_one_note_for_a_pull_request_and_updates_it
    refs = [NOTE, NOTE.with(body: "second\n"), NOTE.with(key: "acme/app#13")].map { |note| temper.write(note)["ref"] }
    assert_equal [refs[0], refs[0]], refs.first(2)
    refute_equal refs[0], refs[2]
    assert_equal "second\n", JSON.parse(File.read(project)).dig("contents", refs[0])
  end

  def test_a_context_temper_refuses_is_reported
    error = assert_raises(Giraffe::Error) { temper("+other/knowledge").write(NOTE) }
    assert_match(/Temper did not take the implementation note: .*forbidden/, error.message)
  end

  def test_a_command_that_names_no_ref_is_refused
    writer = Giraffe::ContextWriters.for({"context_writer" => {"type" => "command", "argv" => [RbConfig.ruby, "-e", "puts 1"]}}, cwd: directory)
    assert_match(/must print a JSON object with a ref/, assert_raises(Giraffe::Error) { writer.write(NOTE) }.message)
  end

  def test_a_configuration_no_writer_accepts_is_refused_when_it_is_read
    [{"type" => "notion"}, {"type" => "temper", "context" => "knowledge"}, {"type" => "command", "argv" => []},
     {"type" => "temper", "context" => CONTEXT, "token" => "x"}].each do |settings|
      assert_raises(Giraffe::Error, settings.inspect) { Giraffe::PostPublicationConfig.validate!("context_writer" => settings) }
    end
  end

  private

  attr_reader :directory, :before

  def project = File.join(directory, "project.json")
  def temper(context = CONTEXT) = Giraffe::ContextWriters.for({"context_writer" => {"type" => "temper", "context" => context}}, cwd: directory)
end
