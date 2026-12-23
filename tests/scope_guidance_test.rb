# frozen_string_literal: true

require_relative "support/harness_fixture"

class ScopeGuidanceTest < Minitest::Test
  REGISTER = {"positive_postconditions" => [{"id" => "P1", "alternatives" => [{"id" => "A"}, {"id" => "B"}]}],
              "negative_face" => [{"id" => "constraint:input"}], "declared_gaps" => [{"id" => "gap:copy", "reason" => "Unknown"}]}.freeze
  NOTE = "gap:copy is a declared gap, not a scope clause: answer it in plain text, without a scope directive. Scope clauses: P1, constraint:input."

  def test_directives_for_registered_clauses_and_mentions_of_the_syntax_are_left_alone
    ["Reply with:\nscope choose P1 A", "Use `scope waive constraint:input -- REASON`.", "The form is `scope waive CLAUSE -- REASON`.",
     "Which scope should this run use?", "The scope waive syntax is optional."].each { |text| assert_equal text, guidance.correct(text) }
  end

  def test_a_directive_for_a_declared_gap_becomes_a_plain_answer
    ["Reply `scope waive gap:copy -- leave it out`", "Reply scope waive gap:copy", "Reply scope waive gap:copy -- REASON"].each do |text|
      assert_equal "Reply a plain-text answer about gap:copy\n\n#{NOTE}", guidance.correct(text)
    end
    assert_equal "Either:\n- scope choose P1 A\n- a plain-text answer about gap:copy\n\n#{NOTE}",
                 guidance.correct("Either:\n- scope choose P1 A\n- scope waive gap:copy -- leave it out")
  end

  def test_an_id_the_brief_does_not_have_is_named_too
    assert_includes guidance.correct("scope waive N9 -- REASON"), "N9 is not a scope clause: answer it in plain text"
  end

  def test_the_inputs_name_clauses_with_their_options_and_gaps_apart
    assert_equal({"scope_clauses" => [{"id" => "P1", "alternatives" => %w[A B]}, {"id" => "constraint:input"}], "declared_gap_ids" => ["gap:copy"]}, guidance.inputs)
  end

  private

  def guidance = Giraffe::ScopeGuidance.new(REGISTER)
end

class InvestigateScopeGuidanceTest < Minitest::Test
  include HarnessFixture

  def test_an_open_question_never_suggests_a_waiver_that_answer_refuses
    run = asked("What should the copy say? If it does not matter:\nscope waive gap:copy -- REASON")
    question = run.state["questions"].first
    assert_match(/matter:\na plain-text answer about gap:copy\n\ngap:copy is a declared gap/, question["text"])
    assert_equal ["gap:copy"], inputs_of_calls_to("investigate").first["declared_gap_ids"]
    assert_refused_then_answered(run, id: question["id"])
  end

  def test_a_suggested_waiver_of_a_real_clause_is_accepted_as_shown
    run = asked("Drop it?\nscope waive constraint:input -- REASON")
    question = run.state["questions"].first
    run.answer(question["id"], text: question["text"].lines.last)
    assert_equal "constraint:input", run.state.dig("answers", question["id"], "scope_rulings", 0, "clause_id")
  end

  private

  def asked(text)
    data = script.merge("investigate" => [{"questions" => [text]}])
    data["triage"][0]["outcome_register"]["declared_gaps"] = [{"id" => "gap:copy", "reason" => "The ticket does not give the wording."}]
    start.tap { |run| execute(run, data: data) }
  end

  def assert_refused_then_answered(run, id:)
    error = assert_raises(Giraffe::Error) { run.answer(id, text: "scope waive gap:copy -- fine") }
    assert_match(/\Aunknown scope clause gap:copy; gap:copy is a declared gap.*Scope clauses: outcome:greeting, constraint:input\.\z/, error.message)
    run.answer(id, text: "Any wording will do.")
    assert_empty run.state["questions"]
  end
end
