# frozen_string_literal: true

require_relative "driver"
require_relative "survey"

module Giraffe
  module Project
    # Ticks a project until every issue is delivered or nothing more can happen without a person. Issue runs are
    # separate processes, so stopping this loop stops none of them and running it again picks up where they are.
    class Runner
      INTERVAL = 30

      REPORT = ->(line) { warn line }

      def self.every(seconds) = -> { sleep(seconds) }

      def initialize(project, driver: Driver.new(project), pause: Runner.every(INTERVAL), report: REPORT)
        @project, @driver, @pause, @report = project, driver, pause, report
        @seen = {}
      end

      def call
        pause.call until (outcome = advance)
        outcome
      rescue Cancelled
        result("cancelled", tick: {})
      end

      private

      attr_reader :project, :driver, :pause, :report, :seen

      # Whether anything was working is read before the tick: an issue that finishes during it still gets another tick.
      def advance
        working = survey.working?
        tick = driver.tick.tap { announce }
        settled(tick, working: working)
      rescue RunLocked
        nil
      end

      def settled(tick, working:)
        return result("delivered", tick: tick) if project.reload!.state["status"] == "delivered"
        result("stopped", tick: tick) unless working || tick["launched"].any? { |launch| launch["launched"] }
      end

      def survey = Survey.new(project.reload!)

      def announce
        lines = survey.rows.to_h { |row| [row["issue"], row.values_at("status", "reason", "pr_url").compact.join(" | ")] }
        (lines.to_a - seen.to_a).each { |issue, line| report.call("#{issue}: #{line}") }
        @seen = lines
      end

      def result(status, tick:)
        {"path" => project.path, "run_id" => project.id, "status" => status, "issues" => survey.rows,
         "waiting_on" => tick["waiting_on"], "refused" => tick["refused"]}.compact
      end
    end
  end
end
