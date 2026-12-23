# frozen_string_literal: true

require_relative "../../pr_graph/contracts/outcome_contract"
require_relative "../run"
require_relative "../steps/verify/checks_cache"

module Giraffe
  module Eval
    # Translates a Giraffe run's journal and artifacts into chronological trace events with accurate pass/fail status.
    class GiraffeTrace
      def self.events(journal_path)
        return [] unless journal_path && File.file?(journal_path)
        new(Run.load(journal_path)).events
      rescue StandardError
        []
      end

      def initialize(run, contract: PrGraph::OutcomeContract.new)
        @run, @contract = run, contract
      end

      def events
        run.events.flat_map { |event| translate(event) } + unfinished_verify_events
      end

      private

      attr_reader :run, :contract

      def snapshot = @snapshot ||= run.coordinator.snapshot
      def outcomes = snapshot.fetch("outcomes", {})
      def artifacts = snapshot.fetch("artifacts", [])

      def translate(event)
        return [] unless event.is_a?(Hash) && event["e"] == "node" && event["phase"] == "done"
        attempt = event["attempt_id"]
        return [reproduce_event(attempt)].compact if event["node"] == "REPRODUCE"
        return [{kind: :edit, paths: ["lib/giraffe_build"]}] if event["node"] == "BUILD"
        event["node"] == "VERIFY" ? verify_events(attempt) : []
      end

      # VERIFY keeps its passing checks in the run's state before its audits, so a pause or a timeout there does not undo
      # them. They count only for the commit the last BUILD finished on, with no BUILD opened since.
      def unfinished_verify_events
        return [] unless verify_unfinished?
        results = run.state.dig("runtime", Steps::Verify::ChecksCache::SECTION, final_candidate, "results")
        Array(results).select { |check| check["exit_code"] == 0 }.map { |check| check_event(check) }
      end

      def verify_unfinished?
        nodes = run.events.select { |event| event.is_a?(Hash) && event["e"] == "node" }
        built = nodes.rindex { |event| event.values_at("node", "phase") == %w[BUILD done] }
        !built.nil? && nodes.drop(built + 1).none? { |event| event["node"] == "BUILD" || event.values_at("node", "phase") == %w[VERIFY done] }
      end

      def final_candidate
        artifacts.select { |row| row["family"] == "build_manifest" }.max_by { |row| row["seq"] }&.fetch("candidate_sha")
      end

      def reproduce_event(attempt)
        report = read_family("repro_report", attempt_id: attempt)
        return unless report && report["status"] == "reproduced" && Array(report["evidence"]).any?
        {kind: :reproduce, command: "repro_report", exit_code: 0}
      end

      def verify_events(attempt)
        report = read_family("verification", attempt_id: attempt)
        return events_from_checks(report) if report
        fallback_verify(attempt)
      end

      def events_from_checks(report)
        checks = Array(report["checks"])
        return [{kind: :verify, command: "verify", exit_code: report["failures"].to_i.zero? ? 0 : 1}] if checks.empty?
        checks.map { |check| check_event(check) }
      end

      # Each check speaks only for itself: a clean RuboCop run is not a passing test, nor the other way round.
      def check_event(check)
        label = check.fetch("command") { check.fetch("label", "verify") }
        command = label.is_a?(Array) ? label.join(" ") : label.to_s
        {kind: :check, command: command, exit_code: check["exit_code"].to_i, test_output: check.key?("test_summary")}
      end

      def fallback_verify(attempt)
        rows = Array(outcomes[attempt])
        passed = rows.any? && rows.all? { |row| row["pass"] == true }
        [{kind: :verify, command: verify_label, exit_code: passed ? 0 : 1}]
      end

      def read_family(family, attempt_id:)
        record = artifacts.find { |row| row["family"] == family && row["attempt_id"] == attempt_id }
        record && contract.read_artifact!(record, artifact_path: run.path)
      rescue StandardError
        nil
      end

      def verify_label
        groups = [run.config["checks"], run.config["verify_checks"], run.config["lint"]].compact
        text = groups.flatten.map(&:to_s).join(" ")
        ["verify", ("rubocop" if text.match?(/\brubocop\b/i)), ("sandi" if text.match?(/\bsandi\b/i))].compact.join(" ")
      end
    end
  end
end
