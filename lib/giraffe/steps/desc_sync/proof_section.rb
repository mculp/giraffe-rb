# frozen_string_literal: true

require_relative "../../errors"
require_relative "../../pull_request_summary"
require_relative "../post_publication"

module Giraffe
  module Steps
    class DescSync < PostPublication
      # The proof Desc Sync attaches when its extra_evidence option is on: the screenshots, demos and validation results
      # that belong to the current pull request head, set against each acceptance criterion by clause id. Evidence made
      # for any other head is left out and named as stale. A criterion with no proof is written as missing and is never
      # reported as satisfied. Reading is all it does; it makes no outside call.
      class ProofSection
        HEADING = "### Proof for acceptance criteria"
        FAMILIES = %w[verification validation browser_review].freeze

        def initialize(context, candidate, sources: nil, format: nil)
          @context, @candidate = context, candidate
          @sources = Array(sources).empty? ? FAMILIES : Array(sources) & FAMILIES
          @format = format || "bullets"
          @stale = []
        end

        # One row per clause: its id, criterion and the proof found for it (empty when missing).
        def rows = @rows ||= rulings.then { |table| @context.clause_ids.map { |id| row(id, table[id]) } }

        def missing = rows.select { |row| row["proof"].empty? && !row["waived"] }.map { |row| row["clause_id"] }

        def text
          lines = [item("heading", HEADING), "", item("head", "Evidence for head `#{@candidate}`.")]
          lines += rows.map { |row| item("clause-#{row['clause_id']}", line(row)) }
          lines += ["", item("stale", "Ignored as stale (not for this head): #{@stale.uniq.join(', ')}.")] if @stale.any?
          lines.join("\n")
        end

        private

        def item(id, text) = PullRequestSummary.item(id, text: text)

        # Each family read once and in a fixed order, so the stale ones are named the same way every time.
        def evidence = @evidence ||= @sources.to_h { |family| [family, current(family)] }

        # The audit's ruling for each clause is structural mapping input, read independently of display sources.
        def rulings
          audit = (evidence["verification"] || current("verification"))&.dig("ac_audit")
          return {} unless audit && audit["candidate_sha"] == @candidate
          audit.fetch("clauses", []).to_h { |ruling| [ruling["clause_id"], ruling] }
        end

        def row(id, ruling)
          return {"clause_id" => id, "criterion" => "", "proof" => [], "waived" => ruling["question_id"]} if ruling&.dig("verdict") == "waived"
          refs = ruling && ruling["verdict"] == "met" ? Array(ruling["evidence"]).map { |entry| entry["ref"].to_s } : nil
          {"clause_id" => id, "criterion" => ruling&.dig("criterion").to_s, "proof" => refs ? proof_for(refs) : []}
        end

        # A passing validation supports a clause only next to proof the audit tied to that clause.
        def proof_for(refs)
          found = screenshots(refs) + demos(refs)
          found.any? ? found + validations : found
        end

        def screenshots(refs)
          return [] unless @sources.include?("verification")
          Array(evidence["verification"]&.dig("screenshots")).select { |shot| refs.include?(shot["name"]) }
            .map { |shot| "screenshot #{shot['name']} (sha256 #{shot['sha256'].to_s[0, 12]}, #{shot['bytes']} bytes)" }
        end

        def demos(refs)
          return [] unless @sources.include?("browser_review")
          Array(evidence["browser_review"]&.dig("scenarios")).select { |scenario| refs.include?(scenario["name"]) && scenario["status"] == "passed" }
            .map { |scenario| "demo #{scenario['name']} (passed)" }
        end

        def validations
          return [] unless @sources.include?("validation")
          validation = evidence["validation"]
          return [] unless validation && validation["status"] == "passed"
          ["validation passed (exit #{validation['exit_code']})"]
        end

        def line(row)
          return "- `#{row['clause_id']}` · Waived by operator (answer `#{row['waived']}`)." if row["waived"]
          proof_line(row)
        end

        def proof_line(row)
          label = row["criterion"].gsub(/\s+/, " ").strip
          label = label.empty? ? "" : " #{label}"
          missing = row["proof"].empty?
          prefix = @format == "checklist" ? (missing ? "- [ ] " : "- [x] ") : "- "
          "#{prefix}`#{row['clause_id']}`#{label}: #{missing ? '**MISSING PROOF** (not counted as satisfied)' : row['proof'].join('; ')}"
        end

        # Evidence of a family, only when it was made for this head. Absent evidence is simply absent.
        def current(family)
          content = fetch(family)
          return content if content.nil? || content["candidate_sha"] == @candidate
          @stale << family
          nil
        end

        def fetch(family)
          @context.artifact(family)
        rescue Error
          nil
        end
      end
    end
  end
end
