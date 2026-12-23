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

    # The root and the proof's own directory for a path inside a proof checkout, or nil for any other path. Only a root
    # directly in the temporary directory counts, so no directory a candidate names can pass for one. On macOS that
    # directory is reached through a link, and a path may be written either way.
    def self.place_of(path, tmp: Dir.tmpdir)
      [tmp, File.realpath(tmp)].uniq.filter_map { |base| place_under(base, path: File.expand_path(path)) }.first
    end

    def self.place_under(base, path:)
      root, own = Pathname.new(path).relative_path_from(base).each_filename.first(2)
      Place.new(root: File.join(base, root), own: File.join(base, root, own)) if own && root.start_with?(PREFIX)
    end
    private_class_method :place_under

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
