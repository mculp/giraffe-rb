# frozen_string_literal: true

require_relative "errors"

module Giraffe
  # Append-only runtime record of BUILD batches that paused with uncommitted edits, and of the recovery taken for each.
  # Entries are keyed by the batch ("build:<attempt>:<unit>") in two runtime sections. Neither the call ledger nor the
  # pinned config is touched.
  class BuildInterruptions
    INTERRUPTIONS = "interruptions"
    TURN_GRANTS = "turn_grants"
    REASONS = %w[questions max_turns timeout].freeze

    def initialize(run)
      @run = run
    end

    def interruption(key) = section(INTERRUPTIONS)[key]

    def open(key)
      entry = interruption(key)
      entry if entry && entry["status"] == "open"
    end

    def open_entries = section(INTERRUPTIONS).values.select { |entry| entry["status"] == "open" }
    def turn_grant(key) = section(TURN_GRANTS)[key]

    # edits names the "modified" and "untracked" paths the pause left in the tree; a stop with a clean tree has none.
    def open!(key, head:, reason:, edits: {})
      write(INTERRUPTIONS, key: key, entry: entry(key, head: head, reason: reason, edits: edits))
    end

    def entry(key, head:, reason:, edits: {})
      raise Error, "unknown interruption reason: #{reason}" unless REASONS.include?(reason)
      entry = {"unit_key" => key, "head" => head, "reason" => reason,
               "modified" => Array(edits["modified"]), "untracked" => Array(edits["untracked"]), "status" => "open"}
      edits["assignment"] ? entry.merge("assignment" => edits["assignment"]) : entry
    end

    # The given runtime with the entry recorded, for a write that carries it along with something else.
    def opened(runtime, key:, entry:)
      runtime.merge(INTERRUPTIONS => runtime.fetch(INTERRUPTIONS, {}).merge(key => entry))
    end

    # action is "kept" or "discarded"; the open entry is replaced by a resolved one under the same key.
    def resolve!(key, action:, resume: nil)
      entry = interruption(key) or raise Error, "no interruption recorded for #{key}"
      write(INTERRUPTIONS, key: key, entry: entry.merge("status" => "resolved", "action" => action, "resume" => resume))
    end

    # Granted turns accumulate per unit; the marker names the resume that granted them.
    def grant_turns!(key, amount:, resume:)
      raise Error, "extra turns must be a positive integer" unless amount.is_a?(Integer) && amount.positive?
      prior = turn_grant(key)
      grants = (prior ? prior["grants"] : []) + [{"amount" => amount, "resume" => resume}]
      write(TURN_GRANTS, key: key, entry: {"unit_key" => key, "amount" => grants.sum { |grant| grant["amount"] }, "grants" => grants})
    end

    private

    attr_reader :run

    def section(name) = run.state.fetch("runtime", {}).fetch(name, {})
    def write(name, key:, entry:) = run.checkpoint_entry(name, key: key, value: entry)
  end
end
