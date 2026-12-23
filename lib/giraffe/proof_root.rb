# frozen_string_literal: true

require "fileutils"
require "pathname"
require "tmpdir"

module Giraffe
  # The one directory that every proof checkout under way sits in, made for the first and removed after the last. It is
  # what lets the sandbox tell a proof's own checkout from the others, which its code must not be able to write to: the
  # harness runs git in those, outside any sandbox.
  class ProofRoot
    PREFIX = "giraffe-proofs-"
    Place = Data.define(:root, :own)

    # The root and the proof's own directory for a path inside a proof checkout, or nil for any other path.
    def self.place_of(path)
      own, root = Pathname.new(path).ascend.each_cons(2).find { |_child, parent| parent.basename.to_s.start_with?(PREFIX) }
      own && Place.new(root: root.to_s, own: own.to_s)
    end

    def initialize
      @lock, @users = Mutex.new, 0
    end

    # The block gets an empty directory of its own, which goes when the block ends.
    def directory(&) = within(enter, &)

    private

    attr_reader :lock, :users, :path

    def within(root, &)
      Dir.mktmpdir("giraffe-proof-", root, &)
    ensure
      leave
    end

    def enter
      lock.synchronize do
        @path = Dir.mktmpdir(PREFIX) if users.zero?
        @users = users + 1
        path
      end
    end

    def leave
      lock.synchronize do
        @users = users - 1
        FileUtils.remove_entry(path) if users.zero?
      end
    end
  end
end
