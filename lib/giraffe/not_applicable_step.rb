# frozen_string_literal: true

require "json"

module Giraffe
  # A Reproduce attempt that recorded not_applicable (a feature, not a reported defect) did nothing, so its row reads as
  # skipped, with the report's reason. Only the view changes: the node stays completed for the coordinator and the
  # repro_report is untouched.
  module NotApplicableStep
    module_function

    def mark(run, row:, artifacts: nil)
      return row unless row["id"] == "REPRODUCE" && row["status"] == "completed"
      report = report_of(run, attempt: row.dig("attempts", -1, "attempt_id"), artifacts: artifacts)
      return row unless report && report["status"] == "not_applicable"
      reason = report["reason"].to_s
      row.merge("run_state" => "skipped", "reason" => reason, "skip" => {"rule" => "not_applicable", "reason" => reason})
    end

    def report_of(run, attempt:, artifacts: nil)
      records = artifacts || run.coordinator.snapshot.fetch("artifacts")
      record = records.find do |artifact|
        artifact["family"] == "repro_report" && artifact["status"] == "current" && (attempt.nil? || artifact["attempt_id"] == attempt)
      end
      read_report(run, record: record)
    end

    def read_report(run, record:)
      path = record && File.join(run.directory, record.fetch("content_ref"))
      path && File.file?(path) && !File.symlink?(path) ? JSON.parse(File.binread(path)) : nil
    rescue JSON::ParserError, SystemCallError, KeyError, PrGraph::ContractError
      # A tampered or missing artifact is flagged per artifact elsewhere; it must not hide the rest of the graph.
      nil
    end
  end
end
