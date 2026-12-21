# frozen_string_literal: true

require "open3"

module PrGraph
  # Stops a process started with `pgroup: true` and everything it spawned, including descendants that
  # moved to their own session or process group: TERM, a moment to exit, then KILL.
  module ProcessGroup
    module_function

    def terminate(pid)
      return unless pid.is_a?(Integer) && pid > 1 && pid != Process.pid

      reaper = Reaper.new(pid, table: snapshot)
      reaper.signal("TERM")
      sleep 0.05
      reaper.signal("KILL")
    end

    # Rows of [pid, ppid, pgid] from `ps`; empty when `ps` is missing, denied or fails.
    def snapshot
      out, status = Open3.capture2("ps", "-eo", "pid=,ppid=,pgid=", err: File::NULL)
      status.success? ? out.lines.filter_map { |line| parse(line) } : []
    rescue StandardError
      []
    end

    def parse(line)
      row = line.split
      row.map(&:to_i) if row.size == 3 && row.all?(/\A\d+\z/)
    end

    # Works out which pids and process groups belong to a root pid by walking a process table.
    class Reaper
      def initialize(root, table:)
        @table = table
        @root = root
      end

      def targets
        @targets ||= (candidates + [root]).uniq.select { |t| safe?(t) }
      end

      def signal(name)
        targets.each do |target|
          Process.kill(name, target)
        rescue Errno::ESRCH, Errno::EPERM
          nil
        end
      end

      private

      attr_reader :root, :table

      def queue = @queue ||= [root]

      def candidates
        [-root] + descendants.flat_map { |row| [-row[2], row[0]] }
      end

      def safe?(target)
        target.abs > 1 && target != Process.pid && target.abs != Process.getpgrp
      end

      def descendants
        children = table.group_by { |row| row[1] }
        queue.flat_map { |parent| fresh(children[parent]) }
      end

      def fresh(rows)
        found = (rows || []).reject { |row| queue.include?(row[0]) }
        queue.concat(found.map(&:first))
        found
      end
    end
  end
end
