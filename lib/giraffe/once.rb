# frozen_string_literal: true

module Giraffe
  # A value worked out by the first thread that asks and handed to the rest, which wait for it. A failure of a kind
  # named in `keep` is part of the answer, so everyone gets it. Any other failure is only the asker's, such as being
  # cancelled, and the next thread works the value out for itself.
  class Once
    def initialize(keep: [], &work)
      @keep, @work, @lock = keep, work, Mutex.new
    end

    def value = lock.synchronize { answer }.call

    private

    attr_reader :keep, :work, :lock

    def answer = @answer ||= settle

    def settle
      result = work.call
      -> { result }
    rescue *keep => error
      -> { raise error }
    end
  end
end
