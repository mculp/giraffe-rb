# frozen_string_literal: true

require "minitest/autorun"
require "minitest/mock"
require "tmpdir"
require_relative "../lib/giraffe"
require_relative "../lib/giraffe/steps/desc_sync"
require_relative "support/harness_doubles"

# When the change moves on, the pull request's title follows it, unless a person has written their own.
class DescSyncTitleTest < Minitest::Test
  SHA = "b" * 40
  PUBLISHED = {"repository" => {"id" => "R_1", "name_with_owner" => "acme/app"},
               "pull_request" => {"id" => "PR_1", "number" => 12, "state" => "open", "head_sha" => SHA, "head_ref" => "fix", "base_ref" => "main"}}.freeze
  Github = Data.define(:description) do
    def reconcile_pr(**) = PUBLISHED
  end
  Run = Data.define(:directory, :state) do
    def workflow = nil
  end
  Git = Data.define(:text) do
    def diff(_worktree, base:) = "#{base}: #{text}"
  end
  # What DESC-SYNC uses of a step's context.
  Context = Struct.new(:run, :github, :git, :title, :inputs, :saved) do
    def runtime = run.state.fetch("runtime")
    def artifact_record(_family) = {"candidate_sha" => SHA}
    def artifact(family) = {"publish_manifest" => PUBLISHED, "verification" => {"specs" => "passed"}}.fetch(family)
    def attempted_artifact(_family) = nil
    def effect(key) = runtime["effects"][key]
    def record_effect(key, record:) = runtime["effects"][key] = record
    def put(_family, content:, **) = self.saved = content
    def finish = saved
    def node = "DESC-SYNC"
    def worktree = "."
    def base_sha = "a" * 40
    def clause_ids = []

    def ask(_role, inputs:)
      self.inputs = inputs
      yield({"title" => title, "body" => "What changed."})
    end
  end

  def setup
    @directory, @description = Dir.mktmpdir("giraffe-title-"), HarnessDoubles::FakeDescription.new
    @effects = {}
    description.title, description.body = "Add --limit to the export", "Old summary"
  end

  def teardown = FileUtils.remove_entry(directory)

  def test_a_title_that_is_no_longer_true_is_replaced
    record = sync("Add --max-rows to the export")
    assert_equal ["Add --max-rows to the export", true], [description.title, record["edited"]]
    assert_equal "Add --limit to the export", context.inputs["current_title"]
  end

  def test_a_title_that_a_person_changed_is_left_alone_however_often_the_change_moves
    description.title = "Export: cap the number of rows"
    ["Add --max-rows to the export", "Add --rows to the export"].each { |title| sync(title) }
    assert_equal "Export: cap the number of rows", description.title
  end

  # It is theirs, although the model would have chosen the same one.
  def test_a_person_keeps_a_title_that_the_model_proposes_too
    description.title = "Add --max-rows to the export"
    ["Add --max-rows to the export", "Add --rows to the export"].each { |title| sync(title) }
    assert_equal "Add --max-rows to the export", description.title
  end

  def test_a_title_from_an_edit_that_was_interrupted_is_not_taken_for_a_persons
    assert_raises(Interrupt) { interrupted { sync("Add --max-rows to the export") } }
    ["Add --max-rows to the export", "Add --rows to the export"].each { |title| sync(title) }
    assert_equal "Add --rows to the export", description.title
  end

  def test_the_next_title_replaces_the_one_this_run_wrote_last
    ["Add --max-rows to the export", "Add --rows to the export"].each { |title| sync(title) }
    assert_equal ["Add --rows to the export", "Add --max-rows to the export"], [description.title, context.inputs["current_title"]]
  end

  def test_an_unchanged_diff_asks_for_nothing_and_edits_nothing
    record = sync("Never asked for", diff: "first")
    assert_equal [false, nil, []], [record["edited"], context.inputs, description.edits]
  end

  private

  attr_reader :directory, :description, :context, :effects

  # GitHub makes the edit, and the run ends before it can record that.
  def interrupted(&)
    edit = description.method(:edit)
    description.stub(:edit, ->(**changes) { edit.call(**changes) && raise(Interrupt) }, &)
  end

  # Each title goes with a diff of its own, as a later commit would bring.
  def sync(title, diff: title)
    run = Run.new(directory: directory, state: {"runtime" => {"effects" => effects, "description_baselines" => {"PR_1" => baseline}}})
    @context = Context.new(run, Github.new(description: description), Git.new(text: diff), title)
    Giraffe::Steps::DescSync.new.call(context)
  end

  def baseline = {"diff_sha256" => Digest::SHA256.hexdigest("#{'a' * 40}: first"), "body_sha256" => "c" * 64, "title" => "Add --limit to the export"}
end
