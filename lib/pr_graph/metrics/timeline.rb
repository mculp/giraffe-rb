# frozen_string_literal: true

require "time"

module PrGraph
  module Metrics
    class Timeline
      NODES = %w[
        TRIAGE INVESTIGATE WORKTREE REPRODUCE PLAN BUILD VERIFY PUBLISH
        CI-WATCH BOT-FEEDBACK SELF-REVIEW VALIDATE REVIEW-APP DESC-SYNC DONE TEST
      ].freeze

      def self.node_order(node) = NODES.index(node) || NODES.size

      def self.timestamp(event)
        Time.parse(event["ts"]) if event["ts"]
      rescue ArgumentError, TypeError
        nil
      end

      def initialize(events)
        @events = events
        @wakes = index("wake", key: "wake_id").values.group_by { |group| group.first["attempt_id"] }
      end

      def timestamps = @timestamps ||= events.filter_map { |event| self.class.timestamp(event) }

      def nodes
        attempts.group_by(&:node).map { |node, rows| summarize(node, rows: rows) }
      end

      private

      attr_reader :events, :wakes

      def attempts
        snapshot = timestamps.max
        index("node", key: "attempt_id").map do |id, rows|
          Attempt.new(rows, wakes: wakes.fetch(id, []), snapshot: snapshot)
        end
      end

      def index(type, key:) = events.select { |event| event["e"] == type }.group_by { |event| event[key] }

      def summarize(node, rows:)
        {node: node, iterations: rows.map(&:iteration).max, attempts: rows.size, open: rows.count(&:open?),
         elapsed: rows.sum(&:elapsed), active: rows.sum(&:active), wait: rows.sum(&:wait)}
      end
    end

    class Attempt
      def initialize(rows, wakes:, snapshot:)
        @first = rows.first
        @start_at = timestamp_of(rows, phase: "start")
        @end_at = timestamp_of(rows, phase: "done")
        @snapshot = snapshot
        @wakes = wakes
      end

      def node = first["node"]
      def iteration = first.fetch("iteration", nil) || first.fetch("iter", nil) || 1
      def open? = end_at.nil?
      def elapsed = start_at && cutoff ? [cutoff - start_at, 0].max : 0
      def active = elapsed - wait

      def wait = @wait ||= waiting_time

      private

      attr_reader :first, :start_at, :end_at, :snapshot, :wakes

      def timestamp_of(rows, phase:)
        event = rows.reverse.find { |row| row["phase"] == phase }
        Timeline.timestamp(event) if event
      end

      def cutoff = end_at || snapshot

      def waiting_time
        return 0 unless start_at && cutoff
        intervals = wakes.filter_map { |group| interval(group) }
        [union_duration(intervals), elapsed].min
      end

      def interval(rows)
        armed = rows.reverse.find { |row| row["state"] == "armed" }
        terminal = rows.reverse.find { |row| %w[fired cancelled expired].include?(row["state"]) }
        from = Timeline.timestamp(armed) if armed
        to = Timeline.timestamp(terminal) if terminal
        bounded_interval(from, to: to) if from
      end

      def bounded_interval(from, to:)
        from = [from, start_at].max
        to = [to || cutoff, cutoff].min
        [from, to] if to > from
      end

      def union_duration(intervals)
        intervals.sort_by(&:first).each_with_object([]) { |bounds, merged| add_interval(bounds, to: merged) }
          .sum { |from, to| to - from }
      end

      def add_interval(bounds, to:)
        from, finish = bounds
        return to << bounds if to.empty? || from > to.last.last
        to.last[1] = [to.last.last, finish].max
      end
    end
  end
end
