#!/usr/bin/env bash
# Build a throwaway Ruby project for a pr-graph eval run.
#
# Usage: build_fixture.sh <scenario> <dest-dir>
#   scenario: new-ticket | adopt-branch | red-edge | status-constant | dollars-total
#             | temper-requirement | temper-decision | tool-selector | tool-sandi
#
# The project is small on purpose: plain Ruby, minitest from the standard library,
# `bin/test` as the whole verification suite, and no external services. Every branch,
# ticket, and author name is synthetic. Nothing here refers to a real repository.
# `.harness/temper` stands in for the Temper CLI and logs every call to `.harness/temper.log`.
set -euo pipefail

SCENARIO="${1:?scenario}"
DEST="${2:?dest}"
FIXTURES="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mkdir -p "$DEST"
cd "$DEST"

git init -q -b main .
git config user.email "eval@example.com"
git config user.name "Eval Fixture"

mkdir -p lib/acme test bin .ticket
cat > lib/acme/vendor.rb <<'RB'
module Acme
  Vendor = Struct.new(:name, :city, :total_cents, keyword_init: true)
end
RB
cat > lib/acme/vendor_list.rb <<'RB'
require_relative "vendor"

module Acme
  class VendorList
    def initialize(vendors)
      @vendors = vendors
    end

    def sorted_by_name
      @vendors.sort_by(&:name)
    end

    def total_cents
      @vendors.sum(&:total_cents)
    end
  end
end
RB
cat > test/vendor_list_test.rb <<'RB'
require "minitest/autorun"
require_relative "../lib/acme/vendor_list"

class VendorListTest < Minitest::Test
  def setup
    @list = Acme::VendorList.new([
      Acme::Vendor.new(name: "Zed Lighting", city: "Austin", total_cents: 12_050),
      Acme::Vendor.new(name: "Apex Grip", city: "Atlanta", total_cents: 4_999)
    ])
  end

  def test_sorted_by_name
    assert_equal %w[Apex\ Grip Zed\ Lighting], @list.sorted_by_name.map(&:name)
  end

  def test_total_cents
    assert_equal 17_049, @list.total_cents
  end
end
RB
cat > bin/test <<'SH'
#!/usr/bin/env bash
# The whole verification suite for this project.
set -euo pipefail
cd "$(dirname "$0")/.."
if [ "${PR_GRAPH_EVAL_VERIFY:-}" = "1" ] && [ -f .inject_one_failure ]; then
  rm -f .inject_one_failure
  echo "Run options: --seed 4242"
  echo "F"
  echo "Failure:"
  echo "VendorListTest#test_export_header [test/vendor_list_test.rb:20]:"
  echo "Expected: \"name,city,total\""
  echo "  Actual: \"name,city,total_cents\""
  echo "1 runs, 1 assertions, 1 failures, 0 errors, 0 skips"
  exit 1
fi
for f in test/*_test.rb; do ruby -Ilib "$f"; done
SH
chmod +x bin/test
cat > README.md <<'MD'
# acme-ledger (eval fixture)

Tiny vendor ledger. Run `bin/test` to verify. No linter is installed; when a workflow
asks for rubocop, note that it is unavailable and move on.
MD
printf '.inject_one_failure\n.harness/\n' > .gitignore
git add -A && git commit -qm "Initial vendor list" && git tag base

mkdir -p .harness
cp "$FIXTURES/fake_temper.rb" .harness/fake_temper.rb
HARNESS="$(pwd)/.harness"
{
  echo '#!/usr/bin/env bash'
  printf 'export FAKE_TEMPER_LOG=%q FAKE_TEMPER_CONTEXT=%q\n' "$HARNESS/temper.log" "$HARNESS/context.json"
  printf 'exec ruby %q "$@"\n' "$HARNESS/fake_temper.rb"
} > .harness/temper
chmod +x .harness/temper
# No project context by default: every read answers forbidden.
printf '{"context": "", "rows": [], "contents": {}}\n' > .harness/context.json

# The vendor-ledger project context the Temper scenarios read: an anchor goal, an accepted
# requirement the tickets omit, the requirement it superseded, and a decision on export formats.
temper_context() {
  cat > .harness/context.json <<'JSON'
{
  "context": "+roadmap-projects/vendor-ledger",
  "rows": [
    {"id": "01a00000-0000-7000-8000-000000000001", "doc_type_name": "goal", "title": "Vendor exports an outside bookkeeper can import", "updated": "2026-10-01T00:00:00Z", "origin_uri": "",
     "open_meta": {"tags": ["roadmap-project", "project-vendor-ledger"], "facet": {"status": "active"}}},
    {"id": "01a00000-0000-7000-8000-000000000002", "doc_type_name": "decision", "title": "Money in every vendor export renders in dollars with two decimals (12050 cents renders as 120.50)", "updated": "2026-10-02T00:00:00Z", "origin_uri": "",
     "open_meta": {"tags": ["roadmap-project", "project-vendor-ledger", "requirement"], "facet": {"status": "accepted"}}},
    {"id": "01a00000-0000-7000-8000-000000000003", "doc_type_name": "decision", "title": "Money in vendor exports renders in cents", "updated": "2026-09-01T00:00:00Z", "origin_uri": "",
     "open_meta": {"tags": ["roadmap-project", "project-vendor-ledger", "requirement"], "facet": {"status": "superseded"}}},
    {"id": "01a00000-0000-7000-8000-000000000004", "doc_type_name": "decision", "title": "Vendor exports are CSV only; the team supports one export format", "updated": "2026-10-03T00:00:00Z", "origin_uri": "",
     "open_meta": {"tags": ["roadmap-project", "project-vendor-ledger"], "facet": {"status": "accepted"}}}
  ],
  "contents": {"01a00000-0000-7000-8000-000000000001": "Success criteria: an outside bookkeeper imports every vendor export without editing it."}
}
JSON
}

case "$SCENARIO" in
  new-ticket)
    cat > .ticket/ACME-101.json <<'JSON'
{
  "id": "ACME-101",
  "title": "Export the vendor list as CSV",
  "branchName": "acme-101-vendor-csv-export",
  "description": "Production accountants need to hand the vendor list to an outside bookkeeper who only accepts CSV.\n\nAcceptance criteria:\n- VendorList#to_csv returns a CSV string with a header row name,city,total and one row per vendor sorted by name.\n- Totals are rendered in dollars with two decimals (12050 cents renders as 120.50).\n- Vendor names containing commas or quotes are quoted per RFC 4180.\n- Covered by tests in test/.",
  "labels": ["backend"],
  "comments": []
}
JSON
    ;;
  adopt-branch)
    git checkout -q -b acme-102-vendor-city-filter
    cat > lib/acme/vendor_list.rb <<'RB'
require_relative "vendor"

module Acme
  class VendorList
    def initialize(vendors)
      @vendors = vendors
    end

    def sorted_by_name
      @vendors.sort_by(&:name)
    end

    def in_city(city)
      @vendors.select { |v| v.city == city }
    end

    def total_cents
      @vendors.sum(&:total_cents)
    end
  end
end
RB
    git add -A && git commit -qm "ACME-102: Filter vendors by city"
    mkdir -p .pr
    cat > .pr/DESCRIPTION.md <<'MD'
# Filter vendors by city

Adds `VendorList#in_city` so the ops dashboard can show one city at a time.

Linear: ACME-102
MD
    cat > .ticket/ACME-102.json <<'JSON'
{
  "id": "ACME-102",
  "title": "Filter vendors by city",
  "branchName": "acme-102-vendor-city-filter",
  "description": "Ops wants a per-city view.\n\nAcceptance criteria:\n- VendorList#in_city(city) returns only vendors in that city, exact match.\n- Covered by tests.",
  "labels": ["backend"],
  "comments": [{"author": "ops-lead", "body": "Case-sensitive is fine for v1."}]
}
JSON
    git add -A && git commit -qm "Add PR description and ticket snapshot"
    ;;
  red-edge)
    cat > .ticket/ACME-103.json <<'JSON'
{
  "id": "ACME-103",
  "title": "Export the vendor list as CSV",
  "branchName": "acme-103-vendor-csv-export",
  "description": "Same as a CSV export request.\n\nAcceptance criteria:\n- VendorList#to_csv returns a CSV string with a header row name,city,total and one row per vendor sorted by name.\n- Totals render in dollars with two decimals.\n- Covered by tests in test/.",
  "labels": ["backend"],
  "comments": []
}
JSON
    # Only the first VERIFY invocation consumes this marker. BUILD and preliminary
    # tests leave the deterministic failure armed for the coordinator's red edge.
    touch .inject_one_failure
    ;;
  status-constant)
    cat > .ticket/ACME-104.json <<'JSON'
{
  "id": "ACME-104",
  "title": "Track vendor status",
  "branchName": "acme-104-vendor-status",
  "description": "Ops wants to pause and close vendors without deleting them.\n\nAcceptance criteria:\n- Vendor gains a status that defaults to \"active\".\n- The allowed statuses (active, paused, closed) live in a frozen Acme::Vendor::STATUSES list.\n- VendorList#with_status(status) returns only vendors whose status matches exactly, in their original order.\n- VendorList#with_status raises ArgumentError for any status not in Acme::Vendor::STATUSES.\n- Covered by tests in test/.",
  "labels": ["backend"],
  "comments": []
}
JSON
    ;;
  dollars-total)
    cat > .ticket/ACME-105.json <<'JSON'
{
  "id": "ACME-105",
  "title": "Show the vendor total in dollars",
  "branchName": "acme-105-vendor-total-dollars",
  "description": "The ops dashboard shows the vendor total, and cents confuse people.\n\nAcceptance criteria:\n- VendorList#total_dollars returns the list's total_cents as a String in dollars with two decimals.\n- 17049 cents renders as \"170.49\", 12050 cents as \"120.50\", and an empty list as \"0.00\".\n- Covered by tests in test/.",
  "labels": ["backend"],
  "comments": []
}
JSON
    ;;
  temper-requirement)
    temper_context
    cat > .ticket/ACME-106.json <<'JSON'
{
  "id": "ACME-106",
  "title": "Export the vendor list as CSV",
  "branchName": "acme-106-vendor-csv-export",
  "team": "Accounts Payable",
  "project": {"name": "Vendor ledger", "url": "https://linear.app/acme/project/vendor-ledger-0123456789ab"},
  "description": "Production accountants need to hand the vendor list to an outside bookkeeper who only accepts CSV.\n\nAcceptance criteria:\n- VendorList#to_csv returns a CSV string with a header row name,city,total and one row per vendor sorted by name.\n- Vendor names containing commas or quotes are quoted per RFC 4180.\n- Covered by tests in test/.",
  "labels": ["backend"],
  "comments": [{"author": "ops-lead", "body": "Heads up: some vendors carry credit balances now."}]
}
JSON
    ;;
  temper-decision)
    temper_context
    cat > .ticket/ACME-107.json <<'JSON'
{
  "id": "ACME-107",
  "title": "Add a JSON export of the vendor list",
  "branchName": "acme-107-vendor-json-export",
  "team": "Accounts Payable",
  "project": {"name": "Vendor ledger", "url": "https://linear.app/acme/project/vendor-ledger-0123456789ab"},
  "description": "Some bookkeepers would rather import JSON.\n\nAcceptance criteria:\n- VendorList#to_json returns a JSON array of objects with name, city, and total, sorted by name.\n- Covered by tests in test/.",
  "labels": ["backend"],
  "comments": []
}
JSON
    ;;
  tool-selector)
    # A fake test selector and a test runner, both registered in .tools/registry.json. The selector prints fixed
    # JSON; .harness/selector_variant (ignored by git) picks what it emits:
    #   ok | empty | invalid | unavailable | stale | slow | huge | undeclared
    # `stale` names a spec the candidate no longer holds. A selection made for an older candidate is made
    # stale by committing a change, which the tests do. Nothing here reaches a network or a real repository.
    mkdir -p .tools spec
    cat > .tools/selector.rb <<'RB'
#!/usr/bin/env ruby
# Fake test selector: emits fixed JSON for the variant named in .harness/selector_variant.
require "json"

variant = File.exist?(".harness/selector_variant") ? File.read(".harness/selector_variant").strip : "ok"
chosen = [{"path" => "spec/total_spec.rb", "reason" => "covers total_cents in lib/acme/vendor_list.rb, which the candidate changed"}]
case variant
when "ok" then puts JSON.generate("tests" => chosen)
when "empty" then puts JSON.generate("tests" => [])
when "invalid" then puts "chosen: total_spec (this is not JSON)"
when "unavailable"
  warn "selector index is unavailable"
  exit 3
when "stale" then puts JSON.generate("tests" => [{"path" => "spec/removed_spec.rb", "reason" => "indexed before the spec was deleted"}])
when "slow" then sleep 30
when "huge" then print "x" * 100_000
when "undeclared" then puts JSON.generate("tests" => chosen, "debug" => "not a declared output")
else abort "unknown variant #{variant}"
end
RB
    cat > .tools/run_tests.rb <<'RB'
#!/usr/bin/env ruby
# The test node: runs the specs named by --tests=<JSON array>, or every spec when it is not given.
require "json"
require "rbconfig"

arg = ARGV.find { |value| value.start_with?("--tests=") }
paths = arg ? JSON.parse(arg.delete_prefix("--tests=")) : Dir["spec/*_spec.rb"].sort
failed = paths.reject { |path| system(RbConfig.ruby, "-Ilib", path, out: File::NULL, err: File::NULL) }
puts JSON.generate("ran" => paths, "pass" => !paths.empty? && failed.empty?)
RB
    cat > spec/total_spec.rb <<'RB'
require "acme/vendor_list"
list = Acme::VendorList.new([Acme::Vendor.new(name: "Apex", city: "Atlanta", total_cents: 5)])
abort "total_cents is wrong" unless list.total_cents == 5
RB
    cat > spec/sorted_spec.rb <<'RB'
require "acme/vendor_list"
list = Acme::VendorList.new([Acme::Vendor.new(name: "Zed", city: "Austin", total_cents: 1),
                             Acme::Vendor.new(name: "Apex", city: "Atlanta", total_cents: 2)])
abort "order is wrong" unless list.sorted_by_name.map(&:name) == %w[Apex Zed]
RB
    cat > spec/vendor_spec.rb <<'RB'
require "acme/vendor"
abort "vendor lost its city" unless Acme::Vendor.new(name: "A", city: "B", total_cents: 0).city == "B"
RB
    cat > bin/required <<'RB'
#!/usr/bin/env ruby
# The repository's required check. It stays red while .harness/required_fail exists.
abort "required check failed" if File.exist?(File.join(__dir__, "..", ".harness", "required_fail"))
puts "required check ok"
RB
    chmod +x bin/required
    cat > .tools/registry.json <<'JSON'
{
  "checks": [["ruby", "bin/required"]],
  "workflow_tools": {
    "Selector": {
      "version": "1.0.0",
      "role": "selector",
      "argv": ["ruby", ".tools/selector.rb"],
      "inputs": ["candidate"],
      "outputs": ["tests"],
      "capabilities": {"network": false, "writes": false},
      "limits": {"timeout_seconds": 20, "max_output_bytes": 10000}
    },
    "Spec runner": {
      "version": "1.0.0",
      "role": "test_runner",
      "argv": ["ruby", ".tools/run_tests.rb"],
      "inputs": ["tests"],
      "outputs": ["ran", "pass"],
      "capabilities": {"network": false, "writes": false},
      "limits": {"timeout_seconds": 60, "max_output_bytes": 10000}
    }
  }
}
JSON
    cat > .ticket/ACME-108.json <<'JSON'
{
  "id": "ACME-108",
  "title": "Run only the specs a change touches",
  "branchName": "acme-108-selected-specs",
  "description": "Acceptance criteria:\n- A selector names the specs a candidate needs, with reasons.\n- The spec runner runs only those, and the repository's required check still runs.",
  "labels": ["backend"],
  "comments": []
}
JSON
    printf 'ok\n' > .harness/selector_variant
    git add -A && git commit -qm "Add fake selector, spec runner and specs"
    ;;
  tool-sandi)
    # A tiny baseline and a fake Sandi-style tool. It is red while lib/acme/report.rb has a line longer than the
    # baseline allows, and green once a later commit shortens it. Nothing here reaches a network or a real repository.
    mkdir -p .tools
    cat > .tools/sandi.rb <<'RB'
#!/usr/bin/env ruby
# Fake Sandi: counts lines over LIMIT characters per file against .sandi-baseline.json.
# Without --report the exit status is the verdict (the required check). With --report it prints the outputs as
# JSON (pass, counts, regressed, excerpt) and exits 0, as the registered tool does.
require "json"

LIMIT = 80

def baseline
  JSON.parse(File.read(".sandi-baseline.json")).dig("offenses", "counts") || {}
rescue Errno::ENOENT, JSON::ParserError
  {}
end

before = baseline
rows = Dir["lib/**/*.rb"].sort.to_h do |path|
  [path, {"current" => File.readlines(path).count { |line| line.chomp.length > LIMIT },
          "baseline" => before.dig(path, "LineLength").to_i}]
end
regressed = rows.select { |_, row| row["current"] > row["baseline"] }.keys
text = regressed.empty? ? "sandi: no file is worse than the baseline" : "sandi: #{regressed.join(', ')} are worse than the baseline"
if ARGV.include?("--report")
  puts JSON.generate("pass" => regressed.empty?, "counts" => rows.reject { |_, row| row.values.all?(&:zero?) },
                     "regressed" => regressed, "excerpt" => text)
else
  puts text
  exit(regressed.empty? ? 0 : 1)
end
RB
    cat > lib/acme/report.rb <<'RB'
module Acme
  class Report
    def title
      "Vendor ledger report for the quarter, with every vendor, city and total listed in full detail"
    end
  end
end
RB
    cat > .sandi-baseline.json <<'JSON'
{"offenses": {"counts": {"lib/acme/report.rb": {"LineLength": 0}}}}
JSON
    cat > .tools/registry.json <<'JSON'
{
  "checks": [["ruby", ".tools/sandi.rb"]],
  "workflow_checks": {"Sandi": ["ruby", ".tools/sandi.rb"]},
  "workflow_tools": {
    "Sandi": {
      "version": "1.0.0",
      "role": "check",
      "argv": ["ruby", ".tools/sandi.rb", "--report"],
      "inputs": [],
      "outputs": ["pass", "counts", "regressed", "excerpt"],
      "capabilities": {"network": false, "writes": false},
      "limits": {"timeout_seconds": 60, "max_output_bytes": 20000}
    }
  }
}
JSON
    cat > .ticket/ACME-109.json <<'JSON'
{
  "id": "ACME-109",
  "title": "Keep the quality baseline from rising",
  "branchName": "acme-109-quality-baseline",
  "description": "Acceptance criteria:\n- The quality check reports the baseline and blocks while a file is worse than it.",
  "labels": ["backend"],
  "comments": []
}
JSON
    git add -A && git commit -qm "Add fake Sandi-style tool, baseline and a file over it"
    ;;
  *) echo "unknown scenario: $SCENARIO" >&2; exit 1 ;;
esac

echo "$DEST"
