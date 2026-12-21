# frozen_string_literal: true

module Giraffe
  # Single source of truth for run branch names. Pure lexical checks; git's
  # own check-ref-format remains the final backstop when a worktree is made.
  module BranchName
    DEFAULT_PREFIX = "giraffe/"
    LEGACY_PREFIX = "codex/giraffe-"
    FORBIDDEN = %r{[\x00-\x20\x7f~^:?*\[\\]}
    BAD_SEQUENCES = ["..", "//", "@{"].freeze

    module_function

    def normalize_prefix(prefix)
      text = prefix.to_s.strip
      return DEFAULT_PREFIX if text.empty?

      text.end_with?("/") ? text : "#{text}/"
    end

    def for_run(run_id, prefix: nil) = "#{normalize_prefix(prefix)}#{run_id}"

    def legacy_for(run_id) = "#{LEGACY_PREFIX}#{run_id}"

    def resolve(run_id, prefix:, ticket_branch:)
      valid_name?(ticket_branch) ? ticket_branch : for_run(run_id, prefix: prefix)
    end

    def valid_name?(name)
      name.is_a?(String) && !name.strip.empty? && reason_for_name(name).nil?
    end

    def valid_prefix?(prefix)
      prefix.is_a?(String) && !prefix.strip.empty? && valid_name?("#{normalize_prefix(prefix)}run-id")
    end

    def reason(prefix)
      return "must be text" unless prefix.is_a?(String)
      return "must not be blank" if prefix.strip.empty?

      detail = reason_for_name("#{normalize_prefix(prefix)}run-id")
      detail ? "must be a valid git branch prefix (it #{detail})" : "is valid"
    end

    def reason_for_name(name)
      return "must not start with '-' or '/'" if name.start_with?("-", "/")
      return "must not end with '/' or '.'" if name.end_with?("/", ".")
      return "contains a forbidden character" if name.match?(FORBIDDEN)
      return "must not be HEAD" if name == "HEAD"

      sequence_reason(name)
    end

    def sequence_reason(name)
      bad = BAD_SEQUENCES.find { |seq| name.include?(seq) }
      return "contains '#{bad}'" if bad || name == "@"

      "has a component starting with '.' or ending with '.lock'" if name.split("/").any? { |part| part.start_with?(".") || part.end_with?(".lock") }
    end
  end
end
