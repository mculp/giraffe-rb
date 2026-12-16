# frozen_string_literal: true

require "minitest/autorun"
require "minitest/mock"
require "forwardable"
require "timeout"
require "tmpdir"
require "fileutils"
require "rbconfig"
require "socket"
require "etc"
require "open3"
require_relative "../../lib/giraffe/harness"
require_relative "../../lib/giraffe/graph_view"
require_relative "../../lib/giraffe/observer"
require_relative "../../lib/giraffe/resume_recovery"
require_relative "../../lib/giraffe/controller"
require_relative "../fixtures/screens/fit_check"

class HarnessTemperClock
  def sleep(delay) = raise("a real Temper retry sleep of #{delay}s ran in a test; inject sleeper:")
end

# Keep retries observable while using the real backend in each harness.
module HarnessTemperFactory
  MAKE_BACKEND = Giraffe::Backends::Temper.method(:new)

  def new(clock: HarnessTemperClock.new, **options)
    MAKE_BACKEND.call(clock: clock, **options)
  end
end

Giraffe::Backends::Temper.singleton_class.prepend(HarnessTemperFactory)
