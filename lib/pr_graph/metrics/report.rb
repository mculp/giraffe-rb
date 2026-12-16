# frozen_string_literal: true

require_relative "tables"

module PrGraph
  module Metrics
    class Report
      attr_reader :run, :events, :timeline, :usage

      def initialize(run, events:)
        @run, @events = run, events
        @timeline = Timeline.new(events)
        @usage = Usage.new(events)
      end

      def to_h
        {run: run, nodes: timeline.nodes.map { |row| rounded(row) }, usage: usage.by_node, events: events}
      end

      def print = ReportPrinter.new(self).print

      private

      def rounded(row) = row.merge(active: row[:active].round, wait: row[:wait].round, elapsed: row[:elapsed].round)
    end

    class ReportPrinter
      def initialize(report)
        @report = report
      end

      def print
        heading
        TimelineTable.new(report.timeline.nodes).print
        UsageTable.new(report.usage).print
        EventSections.new(report.events).print
      end

      private

      attr_reader :report

      def heading
        puts "# pr-graph run report: #{report.run}"
        info = identity
        puts info.join("  ") if info.any?
        wall_time
        puts
      end

      def identity
        ticket = report.events.filter_map { |event| event["ticket"] if event["e"] == "run_start" }.first
        pr = report.events.filter_map { |event| event["pr"] if event["e"] == "publish" }.first
        [("Ticket: #{ticket}" if ticket), ("PR: ##{pr}" if pr)].compact
      end

      def wall_time
        stamps = report.timeline.timestamps
        puts "Run wall: #{Formatting.duration(stamps.max - stamps.min)} across #{report.events.size} events" if stamps.size >= 2
      end
    end

    class EventSections
      def initialize(events) = @events = events.group_by { |event| event["e"] }

      def print
        section("edge", title: "Red edges") { |rows| edges(rows) }
        section("outcome", title: "Quality proxies") { |rows| outcomes(rows) }
        section("task", title: "Background shells") { |rows| tasks(rows) }
      end

      private

      attr_reader :events

      def section(kind, title:)
        rows = events.fetch(kind, [])
        return if rows.empty?
        puts "\n## #{title}"
        yield rows
      end

      def edges(rows)
        rows.group_by { |event| "#{event['from']} => #{event['to']}" }.each do |route, group|
          puts "  #{route} x#{group.size}"
          group.each { |event| puts "    * #{event['reason']}" if event["reason"] }
        end
      end

      def outcomes(rows)
        rows.group_by { |event| event["kind"] }.each { |kind, group| outcome(kind, group: group) }
      end

      def outcome(kind, group:)
        first = group.first["pass"] ? "first-pass PASS" : "first-pass FAIL"
        findings = group.sum { |event| event.fetch("n", nil) || 0 }
        extra = findings.positive? ? ", #{findings} finding(s)" : ""
        puts "  #{kind}: #{first}, #{group.count { |event| event['pass'] }}/#{group.size} attempts green#{extra}"
      end

      def tasks(rows)
        rows.each { |event| puts "  #{event['node']}: shell #{event['task_id']} (#{event['desc']})" }
      end
    end
  end
end
