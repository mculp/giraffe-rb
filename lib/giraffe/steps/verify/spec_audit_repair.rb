# frozen_string_literal: true

require_relative "../../safe_path"
require_relative "../../../../scripts/spec_audit_contract"

module Giraffe
  module Steps
    class Verify
      # Builds explicit, actionable delete-or-rewrite repair instructions when spec_audit or regression proof
      # reports a test passes without the production change, so BUILD fixes it directly without asking a person.
      class SpecAuditRepair
        TEST_DEF = /\A\s*(?:def\s+(test_[A-Za-z0-9_?!]+)|(?:it|specify|example|test)\s*\(?\s*["']([^"']+)["'])/
        LOOKBACK_LINES = 8

        def self.assignment_for(repairs)
          refs = repairs.map { |item| item.fetch("ref") }.join(", ")
          {"intent" => "Delete or rewrite failing spec_audit tests (#{refs})", "targets" => repairs,
           "policy" => "Delete or rewrite every listed test immediately so it fails on base and under mutation and passes with the change. Never return questions or pause to ask a person."}
        end

        def self.question_refusal(repairs)
          refs = repairs.map { |item| item.fetch("ref") }.join(", ")
          "Do not ask a person about spec_audit / passes_without_change failures (#{refs}). Delete or rewrite those tests directly so they fail without the production change and pass with it."
        end

        def self.noop_refusal(repairs)
          refs = repairs.map { |item| item.fetch("ref") }.join(", ")
          "No files changed for spec_audit / passes_without_change failures (#{refs}). Delete or rewrite the failing test(s) directly so they fail without the production change and pass with it."
        end

        def initialize(worktree:) = @worktree = worktree

        def for(content)
          spec_entries(content) + regression_entries(content)
        end

        private

        attr_reader :worktree

        def spec_entries(content)
          content.dig("spec_audit", "specs").to_a.filter_map { |spec| spec_entry(spec) }
        end

        def spec_entry(spec)
          findings = PrGraph::SpecAuditContract.findings(spec).uniq
          return if findings.empty?
          build_entry(ref: spec.fetch("ref"), behavior: spec["behavior"].to_s, findings: findings)
        end

        def regression_entries(content)
          reg = content["regression"]
          return [] unless reg.is_a?(Hash) && reg.dig("base", "result") == "pass"
          path = reg["spec"].to_s
          [build_entry(ref: path, behavior: "Regression spec must fail on base before the fix", findings: ["passes_without_change"])]
        end

        def build_entry(ref:, behavior:, findings:)
          path, line_text = ref.split(":", 2)
          line = line_text&.to_i
          example = example_name(path: path, line: line) || behavior
          {"ref" => ref, "path" => path, "line" => line, "example" => example, "behavior" => behavior,
           "findings" => findings, "action" => "delete_or_rewrite", "instruction" => instruction(ref: ref, example: example, findings: findings)}
        end

        def instruction(ref:, example:, findings:)
          label = example.to_s.empty? ? ref : "#{ref} (#{example})"
          return "#{label} passes without the production change. Delete or rewrite this test immediately so it fails on base and under mutation and passes with the change. Do not ask a person." if findings.include?("passes_without_change")
          "#{label} failed spec_audit (#{findings.join(', ')}). Delete or rewrite this test immediately so it pins the production behavior and fails under mutation. Do not ask a person."
        end

        def example_name(path:, line:)
          return unless line && line.positive?
          lines = File.readlines(SafePath.new(worktree).file(path), chomp: true)
          scan_example(lines, index: [line - 1, lines.length - 1].min)
        rescue StandardError
          nil
        end

        def scan_example(lines, index:)
          index.downto([index - LOOKBACK_LINES, 0].max) do |pos|
            match = lines[pos]&.match(TEST_DEF)
            return match[1] || match[2] if match
          end
          nil
        end
      end
    end
  end
end
