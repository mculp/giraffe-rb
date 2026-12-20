# frozen_string_literal: true

module GiraffeAbBench
  # Prompt templates for the A/B review topology and research tier arms.
  module Prompts
    SELF_REVIEW_CHECKLIST = <<~TEXT
      Before finishing, run this structured self-introspection checklist:
      1. Re-read `git diff` line by line and verify every requirement and edge case in the task brief.
      2. Check for unintended side effects on existing callers, state files, or return schemas.
      3. Run the relevant Minitest suite(s) via `ruby -Ilib -Itests <test_file>` and confirm 0 failures/errors.
      4. Ensure edits stay minimal, clean, and do not touch unrelated files or commit anything.
    TEXT

    module_function

    BUILD_INTRO = "You are fixing a real engineering issue in this Ruby repository (mculp/giraffe-rb)."
    BUILD_OUTRO = "Inspect the codebase, implement the minimal correct fix in lib/ (and update or add tests if helpful), " \
                  "and run relevant tests with `ruby -Ilib -Itests ...`. Do not run `git commit`."

    def inline_build(task:, checklist: true)
      parts = [BUILD_INTRO, "Task: #{task.fetch('title')}", "Requirements:\n#{task.fetch('prompt')}", BUILD_OUTRO]
      parts << SELF_REVIEW_CHECKLIST.strip if checklist
      parts.join("\n\n")
    end

    def cheap_research(task:)
      <<~PROMPT
        Perform a concise, read-only engineering investigation for this Ruby repository task.
        Do NOT edit any files.

        Task: #{task.fetch("title")}
        Requirements:
        #{task.fetch("prompt")}

        Return a compact brief (max 25 lines) with:
        - Exact file paths and line numbers to inspect/change
        - Root cause in the current code
        - Exact edge cases and public contract requirements
        - Existing test file(s) to run to verify the fix
      PROMPT
    end

    def researched_build(task:, brief:)
      <<~PROMPT
        You are fixing a real engineering issue in this Ruby repository (mculp/giraffe-rb).

        Task: #{task.fetch("title")}
        Requirements:
        #{task.fetch("prompt")}

        Pre-build investigation brief (verify key lines directly before editing):
        #{brief}

        Implement the minimal correct fix in lib/ and verify with `ruby -Ilib -Itests ...`. Do not run `git commit`.

        #{SELF_REVIEW_CHECKLIST.strip}
      PROMPT
    end

    def adversarial_review(task:, diff:)
      <<~PROMPT
        You are a fresh-context adversarial code reviewer for mculp/giraffe-rb. Do NOT edit files.
        Critically verify the candidate diff against EVERY requirement and edge case in the task brief.

        Task: #{task.fetch("title")}
        Requirements:
        #{task.fetch("prompt")}

        Candidate `git diff`:
        ```diff
        #{diff[0, 12_000]}
        ```

        Read the modified files in full to check for missing edge cases, subtle bugs, side effects, or unhandled error paths.
        Reply ONLY with valid JSON (no markdown fences):
        {"verdict":"approve"|"revise","defects":["concrete defect 1", ...]}
      PROMPT
    end

    FIX_OUTRO = "Inspect the current working tree, fix every valid defect, re-run the relevant Minitest file(s) " \
                "with `ruby -Ilib -Itests ...`, and confirm 0 failures. Do not run `git commit`."

    def targeted_fix(task:, defects:)
      bullets = defects.map { |item| "- #{item}" }.join("\n")
      ["An independent code reviewer found defects in your current working-tree diff for:",
       "Task: #{task.fetch('title')}\nRequirements:\n#{task.fetch('prompt')}",
       "Reviewer defects to fix:\n#{bullets}", FIX_OUTRO].join("\n\n")
    end
  end
end
