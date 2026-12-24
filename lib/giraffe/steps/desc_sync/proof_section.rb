# frozen_string_literal: true

require "digest"
require_relative "../../errors"
require_relative "../../pull_request_summary"
require_relative "../post_publication"

module Giraffe
  module Steps
    class DescSync < PostPublication
      # Matches evidence from the current PR head to each acceptance criterion using the audit's references.
      class ProofSection
        HEADING = "### Proof for acceptance criteria"
        FAMILIES = %w[verification validation browser_review].freeze

        def initialize(context, candidate:, sources: nil, format: "bullets")
          @context, @candidate = context, candidate
          @sources = Array(sources).empty? ? FAMILIES : Array(sources) & FAMILIES
          @format = format || "bullets"
        end

        def rows
          @rows ||= rulings.then { |table| context.clause_ids.map { |id| row(id, ruling: table[id]) } }
        end

        def missing = rows.select { |row| row["proof"].empty? && !row["waived"] }.map { |row| row["clause_id"] }

        def fields
          {"proof_sha256" => Digest::SHA256.hexdigest(text), "missing_clause_ids" => missing}
        end

        def text
          lines = [item("heading", text: HEADING), "", item("head", text: "Evidence for head `#{candidate}`.")]
          lines.concat(rows.map { |row| item("clause-#{row['clause_id']}", text: line(row)) })
          lines.concat(stale_lines)
          lines.join("\n")
        end

        private

        attr_reader :context, :candidate, :sources, :format

        def item(id, text:) = PullRequestSummary.item(id, text: text)

        def stale_lines
          families = evidence.stale_families
          return [] if families.empty?

          ["", item("stale", text: "Ignored as stale (not for this head): #{families.join(', ')}.")]
        end

        def evidence
          @evidence ||= build_evidence
        end

        def build_evidence
          ProofEvidence.new(context, candidate: candidate, sources: sources)
        end

        def rulings
          audit = evidence.current("verification")&.dig("ac_audit")
          return {} unless audit && audit["candidate_sha"] == candidate
          audit.fetch("clauses", []).to_h { |ruling| [ruling["clause_id"], ruling] }
        end

        def row(id, ruling:)
          return {"clause_id" => id, "criterion" => "", "proof" => [], "waived" => ruling["question_id"]} if ruling&.dig("verdict") == "waived"

          refs = ruling_refs(ruling)
          {"clause_id" => id, "criterion" => ruling&.dig("criterion").to_s, "proof" => refs ? proof_for(refs, clause_id: id) : []}
        end

        # Without a ruling, as when the workflow skips VERIFY, nothing is cited, and only a demo the plan wrote for the
        # clause proves it. A ruling other than met leaves the clause without proof.
        def ruling_refs(ruling)
          return [] unless ruling
          Array(ruling["evidence"]).map { |entry| entry["ref"].to_s } if ruling["verdict"] == "met"
        end

        # Includes passing validations only when the clause also has matching screenshot or demo proof.
        def proof_for(refs, clause_id:)
          found = screenshots(refs) + demos(refs, clause_id: clause_id)
          found.any? ? found + validations : found
        end

        def screenshots(refs)
          return [] unless sources.include?("verification")
          Array(evidence.current("verification")&.dig("screenshots")).select { |shot| refs.include?(shot["name"]) }
            .map { |shot| "screenshot #{shot['name']} (sha256 #{shot['sha256'].to_s[0, 12]}, #{shot['bytes']} bytes)" }
        end

        # A demo proves a clause the audit cited it for, or one the plan wrote it to show.
        def demos(refs, clause_id:)
          return [] unless sources.include?("browser_review")
          Array(evidence.current("browser_review")&.dig("scenarios")).select { |scenario| scenario["status"] == "passed" && (refs.include?(scenario["name"]) || Array(scenario["outcome_ids"]).include?(clause_id)) }
            .map { |scenario| "demo #{scenario['name']} (passed)" }
        end

        def validations
          return [] unless sources.include?("validation")
          validation = evidence.current("validation")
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
          prefix = format == "checklist" ? (missing ? "- [ ] " : "- [x] ") : "- "
          "#{prefix}`#{row['clause_id']}`#{label}: #{missing ? '**MISSING PROOF** (not counted as satisfied)' : row['proof'].join('; ')}"
        end
      end

      class ProofEvidence
        def initialize(context, candidate:, sources:)
          @context, @candidate, @sources = context, candidate, sources
        end

        def current(family)
          content = documents[family]
          content if current?(content)
        end

        def stale_families
          documents.filter_map { |family, content| family if content && !current?(content) }
        end

        private

        attr_reader :context, :candidate, :sources

        # The audit supplies the clause mapping even when screenshots are excluded from the display.
        def documents
          @documents ||= (sources | ["verification"]).to_h { |family| [family, fetch(family)] }
        end

        def current?(content)
          content && content["candidate_sha"] == candidate
        end

        def fetch(family)
          context.artifact(family)
        rescue Error
          nil
        end
      end

      private_constant :ProofEvidence
    end
  end
end
