# frozen_string_literal: true

require_relative "support/harness_fixture"

class ScopeGuidanceTest < Minitest::Test
  REGISTER = {"positive_postconditions" => [{"id" => "P1", "alternatives" => [{"id" => "A"}, {"id" => "B"}]}],
              "negative_face" => [{"id" => "constraint:input"}], "declared_gaps" => [{"id" => "gap:copy", "reason" => "Unknown"}]}.freeze
  NOTE = "gap:copy is a declared gap, not a scope clause: answer it in plain text, without a scope directive. Scope clauses: P1, constraint:input."
  PLAIN = "a plain-text answer about gap:copy"
  SHARED_LINES = {"scope choose gap:copy A or `scope choose gap:copy B`" => "#{PLAIN}: A or #{PLAIN}: B",
                  "- scope waive gap:copy -- Keep it, or scope waive gap:copy -- Drop it" => "- #{PLAIN}: Keep it, or #{PLAIN}: Drop it",
                  "scope choose P1 A or `scope waive gap:copy`" => "scope choose P1 A or #{PLAIN}",
                  "Use `scope choose gap:copy A or scope choose P1 B`" => "Use `#{PLAIN} A or scope choose P1 B`",
                  "To drop it, reply scope waive copy -- `legacy`" => "To drop it, reply a plain-text answer about copy: `legacy`",
                  "Reply `scope choose copy short or scope choose P1 B`" => "Reply `a plain-text answer about copy short or scope choose P1 B`",
                  "scope waive gap:copy -- Use `puts` here" => "#{PLAIN}: Use `puts` here"}.freeze

  def test_directives_for_registered_clauses_and_mentions_of_the_syntax_are_left_alone
    ["Reply with:\nscope choose P1 A", "Use `scope waive constraint:input -- REASON`.", "The form is `scope waive CLAUSE -- REASON`.",
     "The scope choose syntax is optional.", "Neither scope waive nor `scope choose` applies.", "Use scope waive or scope choose.",
     "Use the scope choose format below:\nscope choose P1 A", "Pick one with a scope choose reply.", "Each `scope waive` needs a reason.", "Which scope should this run use?", "The scope waive syntax is optional."].each { |text| assert_equal text, guidance.correct(text) }
  end

  def test_a_directive_for_a_declared_gap_becomes_a_plain_answer
    ["Reply `scope waive gap:copy`", "Reply scope waive gap:copy", "Reply scope waive gap:copy -- REASON"].each do |text|
      assert_equal "Reply a plain-text answer about gap:copy\n\n#{NOTE}", guidance.correct(text)
    end
    assert_equal "Either:\n- scope choose P1 A\n- a plain-text answer about gap:copy: leave it out\n\n#{NOTE}",
                 guidance.correct("Either:\n- scope choose P1 A\n- scope waive gap:copy -- leave it out")
  end

  def test_the_reasons_offered_for_a_gap_stay_apart_as_choices
    text = "Which?\n- scope waive gap:copy -- Keep the greeting\n- `scope waive gap:copy -- Leave it blank`\nOr reply scope waive gap:copy -- Ask again later."
    assert_equal ["Which?", *["- ", "- ", "Or reply "].zip(["Keep the greeting", "Leave it blank", "Ask again later."]).map { |lead, choice| "#{lead}a plain-text answer about gap:copy: #{choice}" }],
                 guidance.correct(text).lines(chomp: true).first(4)
  end

  def test_every_directive_on_one_line_is_judged_on_its_own
    SHARED_LINES.each { |text, expected| assert_equal expected, guidance.correct(text).lines(chomp: true).first }
  end

  def test_a_choice_inside_a_sentence_for_an_unknown_clause_is_corrected
    assert_match(/\AFor the shorter label, reply a plain-text answer about COPY A\n\nCOPY is not a scope clause/, guidance.correct("For the shorter label, reply scope choose COPY A"))
    assert_match(/\AReply a plain-text answer about copy A\.\n\ncopy is not/, guidance.correct("Reply scope choose copy A."))
    assert_match(/\AReply a plain-text answer about copy short\.\n\ncopy is not/, guidance.correct("Reply scope choose copy short."))
    assert_equal "Reply scope choose P1 A.", guidance.correct("Reply scope choose P1 A.")
  end

  def test_an_article_does_not_hide_a_directive_that_names_an_id
    ["Use the scope choose COPY A", "Send this scope waive copy -- not needed", "Send the scope waive gap:copy", "Send the `scope waive copy`", "Option A scope choose copy"].each do |text|
      assert_match(/ a plain-text answer about (?:gap:)?copy/i, guidance.correct(text))
    end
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
    start(**investigating).tap { |run| execute(run, data: data) }
  end

  def assert_refused_then_answered(run, id:)
    error = assert_raises(Giraffe::Error) { run.answer(id, text: "scope waive gap:copy -- fine") }
    assert_match(/\Aunknown scope clause gap:copy; gap:copy is a declared gap.*Scope clauses: outcome:greeting, constraint:input\.\z/, error.message)
    run.answer(id, text: "Any wording will do.")
    assert_empty run.state["questions"]
  end
end
