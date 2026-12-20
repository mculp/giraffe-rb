# frozen_string_literal: true

module Giraffe
  class Runs
    # One listed run: catalog row enriched with the run snapshot when it can be read.
    Row = Data.define(:run_id, :ticket, :status, :step, :pr, :created_at, :updated_at, :restored) do
      ACTIVE = %w[active running waiting_for_answers paused failed].freeze

      def self.build(row, observer:)
        snapshot = detail(row, observer: observer)
        new(run_id: row["run_id"], ticket: row["ticket"], status: row["status"], step: step(snapshot),
            pr: pr(snapshot), created_at: row["created_at"], updated_at: updated(row, snapshot: snapshot), restored: row["restored"] == true)
      end

      def self.detail(row, observer:)
        observer.read(row["run_id"]).fetch("run")
      rescue StandardError
        {}
      end

      def self.step(snapshot)
        nodes = Array(snapshot["nodes"])
        (nodes.find { |node| ACTIVE.include?(node["status"]) } || nodes.reverse.find { |node| node["status"] == "completed" })&.fetch("id", nil) || "-"
      end

      def self.updated(row, snapshot:)
        Array(snapshot["events"]).last&.fetch("ts", nil) || row["created_at"]
      end

      def self.pr(snapshot)
        pub = snapshot["publication"]
        return unless pub.is_a?(Hash)
        return "https://github.com/#{pub['repository']}/pull/#{pub['number']}" if pub["github_com"] == true
        "#{pub['repository']}##{pub['number']}"
      end
    end
  end
end
