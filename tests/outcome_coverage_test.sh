#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

ruby -I "${SCRIPT_DIR}/../scripts" <<'RUBY'
require "outcome_coverage"

tests = 0

def assert(value, message)
  raise message unless value
end

def rejected(message)
  yield
  raise "expected rejection containing #{message.inspect}"
rescue PrGraph::OutcomeCoverage::CoverageError => e
  raise "expected #{message.inspect}, got #{e.message.inspect}" unless e.message.include?(message)
end

def artifact(id, node, attempt, outcomes, perspective)
  {
    "artifact_id" => id,
    "node" => node,
    "attempt_id" => attempt,
    "covered_outcomes" => outcomes,
    "perspective" => perspective,
    "status" => "current"
  }
end

def add_attempt(contract, attempts, manifests, artifacts, clauses, prior, node, attempt_id, output, polarity, state)
  attempts[attempt_id] = {"node" => node, "state" => "closed"}
  impact = contract.build_impact!(
    PrGraph::OutcomeCoverage::ImpactAttempt.new(node: node, attempt_id: attempt_id, outputs: [output], polarity: polarity),
    clauses: clauses, prior: prior
  )
  manifests[attempt_id] = {
    "result" => {
      "node" => node,
      "state" => state,
      "outcome_impact" => impact,
      "outcome_disposition" => nil
    }
  }
  artifacts << output
end

def projection(contract, clauses, attempts, manifests, artifacts, planned_uncovered = [], waived = {})
  contract.project!(
    {"attempts" => attempts, "manifests" => manifests, "artifacts" => artifacts},
    clauses: clauses,
    planned_uncovered: planned_uncovered,
    waived: waived
  )
end

contract = PrGraph::OutcomeCoverage.new
clauses = ["outcome:ship", "constraint:no-regression"]
attempts = {}
manifests = {}
artifacts = []
current = projection(contract, clauses, attempts, manifests, artifacts)

build_attempt = "11111111-1111-4111-8111-111111111111"
build = artifact(
  "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
  "BUILD",
  build_attempt,
  ["outcome:ship"],
  "author"
)
add_attempt(contract, attempts, manifests, artifacts, clauses, current, "BUILD", build_attempt, build, "advanced", "completed")
current = projection(contract, clauses, attempts, manifests, artifacts)
assert(current.dig("clauses", "outcome:ship", "state") == "covered", "BUILD evidence did not advance coverage")
assert(current.dig("clauses", "outcome:ship", "supports", 0, "perspective") == "author", "evidence perspective was lost")
tests += 1
puts "ok #{tests} - BUILD advances a declared outcome with attributed evidence"

verify_attempt = "22222222-2222-4222-8222-222222222222"
verify = artifact(
  "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
  "VERIFY",
  verify_attempt,
  ["outcome:ship"],
  "automated_check"
)
add_attempt(contract, attempts, manifests, artifacts, clauses, current, "VERIFY", verify_attempt, verify, "contradicted", "failed")
current = projection(contract, clauses, attempts, manifests, artifacts)
assert(current.dig("clauses", "outcome:ship", "state") == "conflicting", "conflict was hidden")
assert(current.fetch("conflicts") == ["outcome:ship"], "conflict list was wrong")
tests += 1
puts "ok #{tests} - VERIFY contradiction is surfaced instead of replacing support"

build["status"] = "superseded"
verify["status"] = "invalidated"
current = projection(contract, clauses, attempts, manifests, artifacts)
assert(current.dig("clauses", "outcome:ship", "state") == "uncovered", "stale evidence still covered the outcome")
assert(current.fetch("history").length == 2, "historical impacts were discarded")
tests += 1
puts "ok #{tests} - invalidation removes current proof while preserving impact history"

browser_attempt = "33333333-3333-4333-8333-333333333333"
browser = artifact(
  "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
  "REVIEW-APP",
  browser_attempt,
  ["constraint:no-regression"],
  "user_observation"
)
add_attempt(contract, attempts, manifests, artifacts, clauses, current, "REVIEW-APP", browser_attempt, browser, "advanced", "completed")
current = projection(contract, clauses, attempts, manifests, artifacts, ["outcome:ship"])
final = contract.finalize!(
  {
    "clauses" => [
      {"outcome_id" => "outcome:ship", "status" => "deliberately_excluded", "reason" => "PLAN bounded this proof outside the run."},
      {"outcome_id" => "constraint:no-regression", "status" => "covered"}
    ]
  },
  clauses: clauses,
  projection: current,
  planned_uncovered: ["outcome:ship"]
)
assert(final.dig("clauses", 1, "evidence", 0, "perspective") == "user_observation", "browser perspective was not retained")
tests += 1
puts "ok #{tests} - terminal disposition permits only a PLAN-declared exclusion"

rejected("leaves outcome clause(s) undeclared") do
  contract.finalize!(
    {"clauses" => [{"outcome_id" => "constraint:no-regression", "status" => "covered"}]},
    clauses: clauses,
    projection: current,
    planned_uncovered: ["outcome:ship"]
  )
end
rejected("was not deliberately excluded by PLAN") do
  contract.finalize!(
    {
      "clauses" => [
        {"outcome_id" => "outcome:ship", "status" => "deliberately_excluded", "reason" => "No proof."},
        {"outcome_id" => "constraint:no-regression", "status" => "covered"}
      ]
    },
    clauses: clauses,
    projection: current,
    planned_uncovered: []
  )
end
tests += 1
puts "ok #{tests} - DONE refuses silent gaps and undeclared exclusions"

unknown_attempt = "44444444-4444-4444-8444-444444444444"
unknown = artifact(
  "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
  "CI-WATCH",
  unknown_attempt,
  ["outcome:not-registered"],
  "external_service"
)
rejected("names undeclared outcome clause outcome:not-registered") do
  contract.build_impact!(
    PrGraph::OutcomeCoverage::ImpactAttempt.new(node: "CI-WATCH", attempt_id: unknown_attempt, outputs: [unknown], polarity: "advanced"),
    clauses: clauses, prior: current
  )
end
tests += 1
puts "ok #{tests} - completion rejects evidence for an undeclared clause"

plan_attempt = "55555555-5555-4555-8555-555555555555"
plan = artifact(
  "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
  "PLAN",
  plan_attempt,
  ["outcome:ship"],
  "author"
)
rejected("PLAN must not introduce concrete outcome evidence") do
  contract.build_impact!(
    PrGraph::OutcomeCoverage::ImpactAttempt.new(node: "PLAN", attempt_id: plan_attempt, outputs: [plan], polarity: "advanced"),
    clauses: clauses, prior: current
  )
end
tests += 1
puts "ok #{tests} - PLAN cannot fabricate a concrete outcome witness"

waive_attempt = "66666666-6666-4666-8666-666666666666"
waive_build = artifact(
  "ffffffff-ffff-4fff-8fff-ffffffffffff",
  "BUILD",
  waive_attempt,
  ["outcome:ship"],
  "author"
)
waiver = {
  "reason" => "Operator waived this clause in INVESTIGATE.",
  "question_id" => "q-waive-1",
  "attempt_id" => "77777777-7777-4777-8777-777777777777",
  "answer_revision" => 3
}
add_attempt(contract, attempts, manifests, artifacts, clauses, current, "BUILD", waive_attempt, waive_build, "advanced", "completed")
waived_projection = projection(contract, clauses, attempts, manifests, artifacts, [], {"outcome:ship" => waiver})
waived_clause = waived_projection.dig("clauses", "outcome:ship")
assert(waived_clause.fetch("state") == "waived", "waived clause was reported as #{waived_clause['state']} instead of waived")
assert(waived_projection.fetch("waived") == ["outcome:ship"], "waived list did not include waived clause")
assert(waived_projection.fetch("uncovered").empty?, "waived clause was listed as uncovered")
assert(waived_clause.fetch("waiver") == waiver, "operator waiver attribution was lost")
assert(waived_clause.fetch("supports").map { |item| item.fetch("artifact_id") } == [waive_build.fetch("artifact_id")], "previous witness was not preserved for inspection")
rejected("cannot be covered while current evidence is waived") do
  contract.finalize!(
    {
      "clauses" => [
        {"outcome_id" => "outcome:ship", "status" => "covered"},
        {"outcome_id" => "constraint:no-regression", "status" => "covered"}
      ]
    },
    clauses: clauses,
    projection: waived_projection,
    planned_uncovered: []
  )
end
rejected("was not waived by an operator scope ruling") do
  contract.finalize!(
    {
      "clauses" => [
        {"outcome_id" => "outcome:ship", "status" => "waived", "reason" => waiver["reason"]},
        {"outcome_id" => "constraint:no-regression", "status" => "waived", "reason" => "Not actually waived."}
      ]
    },
    clauses: clauses,
    projection: waived_projection,
    planned_uncovered: []
  )
end
waived_final = contract.finalize!(
  {
    "clauses" => [
      {"outcome_id" => "outcome:ship", "status" => "waived", "reason" => waiver["reason"]},
      {"outcome_id" => "constraint:no-regression", "status" => "covered"}
    ]
  },
  clauses: clauses,
  projection: waived_projection,
  planned_uncovered: []
)
waived_disposition = waived_final.fetch("clauses").first
assert(waived_disposition.fetch("status") == "waived", "terminal disposition did not preserve waived status")
assert(waived_disposition.fetch("waiver") == waiver, "terminal disposition did not preserve operator attribution")
assert(waived_disposition.fetch("evidence").map { |item| item.fetch("artifact_id") } == [waive_build.fetch("artifact_id")], "terminal disposition dropped previous witness")
done_attempt = "88888888-8888-4888-8888-888888888888"
attempts[done_attempt] = {"node" => "DONE", "state" => "closed"}
done_impact = contract.build_impact!(PrGraph::OutcomeCoverage::ImpactAttempt.new(node: "DONE", attempt_id: done_attempt, outputs: [], polarity: "advanced"), clauses: clauses, prior: waived_projection)
manifests[done_attempt] = {"result" => {"node" => "DONE", "state" => "completed", "outcome_impact" => done_impact, "outcome_disposition" => waived_final}}
replayed = projection(contract, clauses, attempts, manifests, artifacts, [], {"outcome:ship" => waiver})
assert(replayed.dig("clauses", "outcome:ship", "state") == "waived", "replayed DONE projection did not keep waived state")
tests += 1
puts "ok #{tests} - operator waivers stay distinct from covered and uncovered while preserving witnesses and attribution"

puts "1..#{tests}"
RUBY
