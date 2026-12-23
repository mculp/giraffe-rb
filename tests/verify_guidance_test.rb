# frozen_string_literal: true

require_relative "support/harness_fixture"

# What each role is told before it answers, so that it does not spend a call on an answer VERIFY refuses or pauses on.
class VerifyGuidanceTest < Minitest::Test
  include HarnessFixture

  def test_the_spec_audit_is_told_to_cite_each_line_once_and_mutate_production_only
    execute(start_bug, data: bug_script)
    prompt = calls_to("spec_audit").first[:prompt]
    assert_includes prompt, "Every `ref` must be unique: list each `path:line` once"
    assert_includes prompt, "Mutate production source only: never put a file under `tests/`"
  end

  def test_both_roles_that_mark_ui_are_told_a_backend_change_is_not_one
    execute(start, data: script)
    prompts = %w[triage plan].map { |role| calls_to(role).first[:prompt] }
    prompts.each { |prompt| assert_match(/Mark ui=false .*an API, serialization.*redaction/, prompt) }
  end
end
