# frozen_string_literal: true

require "open3"

module PrGraph
  # Stops a process started with `pgroup: true` and everything it spawned, including descendants that
  # moved to their own session or process group: TERM, a moment to exit, then KILL.
  module ProcessGroup
    SNAPSHOT_ARGS = %w[ps -eo pid=,ppid=,pgid=,lstart=].freeze
    private_constant :SNAPSHOT_ARGS

    module_function

    def terminate(pid, reaped: false)
      return unless pid.is_a?(Integer) && pid > 1 && pid != Process.pid

      reaper = Reaper.new(pid, table: reaped ? [] : snapshot)
      reaper.signal("TERM")
      sleep 0.05
      reaper.signal("KILL", check: reaped ? nil : snapshot)
    end

    # Rows of [pid, ppid, pgid, lstart] from `ps`; empty when `ps` is missing, denied or fails.
    def snapshot
      out, status = Open3.capture2(*SNAPSHOT_ARGS, err: File::NULL)
      status.success? ? out.lines.filter_map { |line| parse(line) } : []
    rescue StandardError
      []
    end

    def parse(line)
      parts = line.strip.split(/\s+/, 4)
      return unless parts.size >= 3 && parts[0, 3].all?(/\A\d+\z/)

      [parts[0].to_i, parts[1].to_i, parts[2].to_i, parts[3]]
    end

    # Works out which pids and process groups belong to a live root pid by walking a process table,
    # keeping start-time identities so recycled PIDs are not signaled on the follow-up KILL pass.
    class Reaper
      def initialize(root, table:)
        @root = root
        @table = table
      end

      def targets
        @targets ||= candidates.uniq.select { |target| safe?(target) }
      end

      def signal(name, check: nil)
        active_targets(check).each { |target| send_signal(name: name, target: target) }
      end

      private

      attr_reader :root, :table

      def root_row
        @root_row ||= table.find { |row| row[0] == root }
      end

      def queue = @queue ||= [root]

      def candidates
        return [-root] unless root_row

        [-root, *descendants.flat_map { |row| [-row[2], row[0]] }, root]
      end

      def descendants
        @descendants ||= begin
          children = table.group_by { |row| row[1] }
          queue.flat_map { |parent| fresh(children[parent]) }
        end
      end

      def fresh(rows)
        found = (rows || []).reject { |row| queue.include?(row[0]) }
        queue.concat(found.map(&:first))
        found
      end

      def pid_identities
        @pid_identities ||= begin
          rows = root_row ? [root_row, *descendants] : []
          rows.to_h { |row| [row[0], row[3]] }
        end
      end

      def group_identities
        @group_identities ||= begin
          groups = candidates.select(&:negative?).map(&:abs).uniq
          table.select { |row| groups.include?(row[2]) }.group_by { |row| row[2] }
               .transform_values { |rows| rows.to_h { |row| [row[0], row[3]] } }
        end
      end

      def active_targets(check)
        return targets if check.nil? || check.empty? || pid_identities.empty?

        live = check.to_h { |row| [row[0], [row[2], row[3]]] }
        targets.select { |target| still_same_process?(target: target, live: live) }
      end

      def still_same_process?(target:, live:)
        return true if target == -root
        return matching_group?(pgid: target.abs, live: live) if target.negative?

        matching_pid?(pid: target, live: live)
      end

      def matching_group?(pgid:, live:)
        members = group_identities[pgid]
        return false unless members

        members.any? { |pid, start| live.key?(pid) && live[pid][0] == pgid && (start.nil? || live[pid][1] == start) }
      end

      def matching_pid?(pid:, live:)
        expected = pid_identities[pid]
        return false unless live.key?(pid)

        expected.nil? || live[pid][1] == expected
      end

      def safe?(target)
        target.abs > 1 && target != Process.pid && target.abs != Process.getpgrp
      end

      def send_signal(name:, target:)
        Process.kill(name, target)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
    end
  end
end
