# frozen_string_literal: true

require_relative "turnkey_e2e_scripts"

# Scripted workflow responses for real unmocked messy-repo E2E scenarios.
module MessyRepoE2eScripts
  include TurnkeyE2eScripts

  def hydrated_node_script
    verify_script(ref: "calc.js:1", summary: "Fix calc using fake-pkg",
                  writes: {"calc.js" => "const { factor } = require('fake-pkg');\nmodule.exports = { scale: (n) => n * factor };\n"})
  end

  def monorepo_billing_script
    verify_script(ref: "lib/invoice.rb:1", summary: "Fix invoice total",
                  writes: {"lib/invoice.rb" => "module Invoice\n  def self.total(cents) = cents\nend\n"})
  end

  def dirty_trunk_script
    verify_script(ref: "lib/counter.rb:1", summary: "Fix counter increment",
                  writes: {"lib/counter.rb" => "module Counter\n  def self.next(n) = n + 1\nend\n"})
  end

  private

  def verify_script(ref:, summary:, writes:)
    {"triage" => [triage_clear], "investigate" => Array.new(3) { {"questions" => [], "summary" => summary, "findings" => []} },
     "plan" => [plan_payload(ref)], "build" => [{"output" => {"questions" => [], "summary" => summary}, "writes" => writes}],
     "review" => [{"questions" => [], "summary" => "Looks good", "findings" => []}], "audit" => [audit_payload(ref)]}
  end
end
