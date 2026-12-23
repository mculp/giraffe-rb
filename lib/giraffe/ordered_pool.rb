# frozen_string_literal: true

require_relative "command"

module Giraffe
  # Works through a list on a few threads and answers as a loop over it would: the results in the list's order, or the
  # error the loop would have reached first. Items start in order, so when one fails every earlier item has started and
  # may finish. No later item starts, and the later ones under way are stopped, since nothing they do can count.
  class OrderedPool
    def self.map(items, limit:, &work)
      size = [items.length, limit].min
      size > 1 ? new(items, &work).call(size) : items.map(&work)
    end

    def initialize(items, &work)
      @items, @work = items, work
      @lock, @threads, @waiting = Mutex.new, [], items.each_index.to_a
      @running, @results, @errors = {}, {}, {}
    end

    # However this ends, so have its threads, and with them every command they ran.
    def call(size)
      size.times { threads << Thread.new { drain } }
      threads.each(&:join)
      outcome
    ensure
      finish
    end

    private

    attr_reader :items, :work, :lock, :threads, :waiting, :running, :results, :errors

    def finish
      stop_from(0)
      threads.each(&:join)
    end

    def outcome
      raise errors.min.last if errors.any?
      results.sort.map(&:last)
    end

    def drain
      while (index = claim)
        perform(index)
      end
    end

    # Stopping looks at the same table under the same lock, so it never misses an item that is just starting.
    def claim
      lock.synchronize { waiting.shift&.tap { |index| running[Thread.current] = index } }
    end

    # Any exception at all, since one that only ended its thread would be raised by whichever thread was joined first.
    def perform(index)
      value = work.call(items[index])
      lock.synchronize { results[index] = value }
    rescue Exception => error
      lock.synchronize { errors[index] = error }
      stop_from(index + 1)
    end

    def stop_from(index)
      lock.synchronize do
        waiting.clear
        running.each { |thread, current| Command.stop(thread) if current >= index }
      end
    end
  end
end
