# frozen_string_literal: true

require "digest"
require "json"
require_relative "../../../../scripts/spec_audit_contract"

module Giraffe
  module Steps
    class Verify
      # Turns a red VERIFY artifact into a stable identity for the underlying failure cause, so different
      # verification errors indicate progress instead of tripping the recurrence stop together.
      class FailureIdentity
        HEX = /\b[0-9a-f]{40}(?:[0-9a-f]{24})?\b/i
        UUID = /\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/i
        # A proof checkout is named after the directory it is in. Older runs recorded one that was always named tree.
        PROOF_PATH = %r{(?:[^\s"'(=]*/)?(?<proof>giraffe-proof-[^/\s]+)/(?:tree|\k<proof>)(?=/|\s|\z|['":])}
        SEED = /(?<![\w-])--?seed[= ]\d+\b/i
        TIMING = /\b\d+(?:\.\d+)?\s*(?:ms|s|sec|secs|seconds?|(?:runs|assertions|examples|tests)\/s)\b/i
        TIMESTAMP = /\b\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:?\d{2})?\b/
        PID = /\bpid[= :]\d+\b/i

        def self.for(content) = new(content).to_s

        def initialize(content)
          @content = content
          @reason = content.fetch("reason").to_s
        end

        def to_s
          kind, payload = classify
          digest = Digest::SHA256.hexdigest(JSON.generate([kind, payload]))[0, 16]
          "verification:#{kind}:#{digest}"
        end

        private

        attr_reader :content, :reason

        def classify
          return checks_cause if reason == "Executable verification failed"
          return screen_cause if screen_failure?
          return screens_cause if reason.start_with?("Screens look broken:")

          classify_audit
        end

        def classify_audit
          return ["baseline", [normalize(reason)]] if reason.include?("fails from a clean checkout with no mutation applied")
          return spec_audit_cause if reason.start_with?("spec_audit ")
          return ac_audit_cause if ac_failure?
          return regression_cause if regression_failure?

          ["other", [normalize(reason)]]
        end

        def checks_cause = ["checks", failed_checks]

        def screen_cause
          missing = "This ticket changes what people see and its screen checks left no screenshot"
          return ["screen", ["missing_screenshots"]] if reason == missing

          ["screen", [failed_checks, normalize(reason)]]
        end

        def screens_cause
          rows = content["screens"].to_a.select { |row| row["verdict"] == "broken" }.map { |row| row["name"] }.sort
          ["screens", rows.any? ? rows : [normalize(reason)]]
        end

        def spec_audit_cause
          flagged = content.dig("spec_audit", "specs").to_a.filter_map { |spec| spec_entry(spec) }.sort
          ["spec_audit", flagged.any? ? flagged : [normalize(reason)]]
        end

        def spec_entry(spec)
          unique = PrGraph::SpecAuditContract.findings(spec).uniq.sort
          [spec["ref"], unique] if unique.any?
        end

        def ac_audit_cause
          return ["ac_audit", ["unverifiable", clause_ids_for("unverifiable")]] if reason == "Acceptance criteria remain unverifiable"

          unmet = clause_ids_for("unmet")
          missed = missed_criteria
          return ["ac_audit", ["unmet", unmet, missed]] if unmet.any? || missed.any?
          ["ac_audit", ["contract", normalize(reason)]]
        end

        def missed_criteria
          content.dig("ac_audit", "missed").to_a.select { |row| row["verdict"] == "unmet" }.map { |row| normalize(row["criterion"]) }.sort
        end

        def regression_cause
          reg = content["regression"]
          return ["regression", [normalize(reason)]] unless reg.is_a?(Hash)

          ["regression", [reg["spec"], reg.dig("base", "result"), reg.dig("candidate", "result"), normalize(reason)]]
        end

        def failed_checks
          content["checks"].to_a.reject { |check| check["exit_code"].to_i.zero? }.map do |check|
            [check["command"], normalize(check["excerpt"])]
          end
        end

        def clause_ids_for(verdict)
          content.dig("ac_audit", "clauses").to_a.select { |row| row["verdict"] == verdict }.map { |row| row["clause_id"] }.sort
        end

        def screen_failure?
          reason.start_with?("A screen check failed:") || reason == "This ticket changes what people see and its screen checks left no screenshot"
        end

        def ac_failure? = reason == "Acceptance criteria remain unverifiable" || reason.start_with?("ac_audit ")
        def regression_failure? = reason.start_with?("regression ") || reason.include?("regression spec")

        def normalize(text)
          text.to_s.gsub(UUID, "<uuid>").gsub(HEX, "<sha>").gsub(/\b0x[0-9a-f]+\b/i, "<addr>")
              .gsub(PROOF_PATH, "<tree>").gsub(TIMESTAMP, "<ts>").gsub(PID, "pid=<pid>")
              .gsub(TIMING, "<time>").gsub(SEED, "--seed <n>").gsub(/\s+/, " ").strip
        end
      end
    end
  end
end
