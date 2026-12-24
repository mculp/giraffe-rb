# frozen_string_literal: true

# CI's changelog check: the release notes are cut from CHANGELOG.md, and each line links to its pull request.
number = ENV.fetch("PR_NUMBER")
unreleased = File.read("CHANGELOG.md")[/^## Unreleased$(.*?)(?=^## |\z)/m, 1].to_s
exit if unreleased.lines.any? { |line| line.match?(/\A- \S.*\(##{number}\)\s*\z/) }

warn <<~TEXT
  changelog: CHANGELOG.md has no line for this pull request.
  Under "## Unreleased", add one line that says what changes for the people who use the shop. End it with (##{number}).
  Error: missing changelog line for ##{number}
TEXT
exit 1
