# frozen_string_literal: true

require "json"

module Giraffe
  # Incrementally reads and caches lines of run.state.jsonl by file offset so repeated locked
  # appends on long runs stay O(1) instead of re-parsing the entire journal on every write.
  class StateJournal
    def initialize
      reset!
    end

    def read(file)
      stat = file.stat
      return @rows.dup if unchanged?(stat)
      reset! if rewritten?(stat)
      read_from_offset(file, stat)
      @rows.dup
    end

    def record(file, row)
      @rows << Marshal.load(Marshal.dump(row))
      stat = file.stat
      update_stat(stat, stat.size)
    end

    private

    def reset!
      @rows, @offset, @dev, @ino, @mtime_nsec = [], 0, nil, nil, nil
    end

    def unchanged?(stat)
      same_file?(stat) && stat.size == @offset && stat.mtime.nsec == @mtime_nsec
    end

    def rewritten?(stat)
      return true unless same_file?(stat)
      stat.size < @offset || (stat.size == @offset && stat.mtime.nsec != @mtime_nsec)
    end

    def same_file?(stat) = @ino && stat.ino == @ino && stat.dev == @dev

    def read_from_offset(file, stat)
      file.seek(@offset, IO::SEEK_SET)
      added = file.each_line.map { |line| JSON.parse(line) }
      @rows.concat(added)
      update_stat(stat, file.pos)
    end

    def update_stat(stat, pos)
      @dev, @ino, @offset, @mtime_nsec = stat.dev, stat.ino, pos, stat.mtime.nsec
    end
  end
end
