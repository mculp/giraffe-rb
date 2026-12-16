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

    def self.read(output, exit_code:)
      raw = output[OFFENSES, 1]&.to_i
      return {"exit_code" => exit_code} unless raw
      limit = baseline(output, raw: raw)
      {"exit_code" => exit_code, "raw_offenses" => raw, "baseline_limit" => limit,
       "rule4_files" => rule4_files(output[RULE4, 1]), **ratchet_fields(raw: raw, limit: limit, exit_code: exit_code)}.compact
    end

    def self.ratchet_fields(raw:, limit:, exit_code:)
      return {} unless limit
      delta = raw - limit
      active = limit.positive?
      {"delta_vs_base" => delta, "ratchet_active" => active, "tighten_available" => (exit_code.zero? && raw < limit),
       "summary" => summary_line(raw: raw, limit: limit, delta: delta, active: active)}
    end

    def self.summary_line(raw:, limit:, delta:, active:)
      signed = delta.positive? ? "+#{delta}" : delta.to_s
      noun = raw == 1 ? "offense" : "offenses"
      tag = active ? "ratchet active" : "target 0"
      "Sandi: #{raw} raw #{noun} (#{signed} vs baseline #{limit}, target 0; #{tag})"
    end

    def self.baseline(output, raw:)
      return unless output.match?(CLOSING) && !output.include?("[output omitted]")
      raw + output.scan(METRIC_CHANGE).sum { |before, after| before.to_i - after.to_i }
    end

    def self.rule4_files(list)
      return unless list
      list.strip == "none" ? 0 : list.split(", ").size
    end

    def self.record(run, attempt:, reports:)
      return unless attempt && !reports.empty?
      return if run.state.dig("runtime", "sandi_checks", attempt) == reports
      run.checkpoint_entry("sandi_checks", key: attempt, value: reports)
    end

    def self.tool_report(outputs)
      return unless [true, false].include?(outputs["pass"])
      read(outputs["excerpt"].to_s, exit_code: outputs["pass"] ? 0 : 1)
    end
  end
end
