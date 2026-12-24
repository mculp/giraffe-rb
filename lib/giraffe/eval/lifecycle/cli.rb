# frozen_string_literal: true

require "fileutils"
require_relative "../../utf8"

Giraffe::Utf8.configure!
require_relative "bench"
require_relative "options"

module Giraffe
  module Eval
    module Lifecycle
      # scripts/lifecycle_bench.rb's one call. Exits 0 when done, 1 when a ticket is broken or a trial was not graded, 2 when
      # refused.
      class Cli
        HOME = File.expand_path("../../../../.giraffe/evals", __dir__)

        # A bench runs for an hour or more, so each trial is told as it ends.
        def self.call(argv, io: $stdout.tap { |out| out.sync = true }) = new(io).call(argv)

        def initialize(io)
          @io = io
        end

        def call(argv)
          options = Options.parse(argv)
          Bench.new(options, out_dir: place(options[:out_dir]), io: io).call ? 0 : 1
        rescue Error => e
          refuse(e)
        end

        private

        attr_reader :io

        def refuse(error)
          warn("lifecycle_bench: #{error.message}")
          2
        end

        # A default directory ignores itself, so results do not dirty the repository.
        def place(chosen)
          return File.expand_path(chosen) if chosen
          FileUtils.mkdir_p(HOME)
          File.write(File.join(HOME, ".gitignore"), "*\n")
          File.join(HOME, "lifecycle-#{Time.now.utc.strftime('%Y%m%dT%H%M%S')}-#{Process.pid}")
        end
      end
    end
  end
end
