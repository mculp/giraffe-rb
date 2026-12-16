# frozen_string_literal: true

module Giraffe
  # Reads the actual Sandi report before check output is shortened. The exit status reflects
  # the ratchet. The summary reflects the offenses that exist on the checked candidate.
  module SandiStatus
    OFFENSES = /^offenses: (\d+) \([^\n]*\) in \d+ of \d+ files\r?$/
    RULE4 = /^entry points over \d+ constants? \(rule 4\): (.+)\r?\n/
    CLOSING = /^(?:ok: no count rose above the baseline|FAILED: a count rose above the baseline, which only shrinks)\s*\z/
    METRIC_CHANGE = /^(?:improved|worse): .+ (?:AbcSize|BlockLength|BlockNesting|ClassLength|CollectionLiteralLength|CyclomaticComplexity|MethodLength|ModuleLength|ParameterLists|PerceivedComplexity) (\d+) -> (\d+)\r?$/

    def self.command?(argv)
      argv == ["sandi"] || Array(argv).last(3) == %w[bundle exec sandi]
    end

    def self.read(output, exit_code)
      report = {"exit_code" => exit_code}
      raw = output[OFFENSES, 1]&.to_i
      return report unless raw
      report.merge("raw_offenses" => raw, "baseline_limit" => baseline(output, raw),
                   "rule4_files" => rule4_files(output[RULE4, 1])).compact
    end

    def self.baseline(output, raw)
      return unless output.match?(CLOSING) && !output.include?("[output omitted]")
      raw + output.scan(METRIC_CHANGE).sum { |before, after| before.to_i - after.to_i }
    end

    def self.rule4_files(list)
      return unless list
      list.strip == "none" ? 0 : list.split(", ").size
    end

    def self.record(run, attempt, reports)
      return unless attempt && !reports.empty?
      return if run.state.dig("runtime", "sandi_checks", attempt) == reports
      run.checkpoint_entry("sandi_checks", attempt, reports)
    end

    def self.tool_report(outputs)
      return unless [true, false].include?(outputs["pass"])
      read(outputs["excerpt"].to_s, outputs["pass"] ? 0 : 1)
    end
  end
end
