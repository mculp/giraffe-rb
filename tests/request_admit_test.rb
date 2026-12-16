# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "securerandom"
require_relative "../lib/giraffe/controller"

class RequestAdmitTest < Minitest::Test
  private attr_reader :dir, :run_id

  def setup
    @dir = Dir.mktmpdir("request-admit-")
    @run_id = SecureRandom.uuid
  end

  def teardown = FileUtils.remove_entry(dir)

  def request = Giraffe::Request.new(dir, id: "retry-1", payload: ["resume"])

  def test_a_retried_request_replays_without_rechecking_current_state
    checks = 0
    admit = -> { checks += 1; raise Giraffe::Error, "state moved on" if checks > 1 }
    assert_equal run_id, request.once(run_id, admit: admit) { run_id }
    assert_equal run_id, request.once(run_id, admit: admit) { flunk "must not run again" }
    assert_equal 1, checks
  end

  def test_a_refused_new_request_does_not_burn_its_id
    refuse = -> { raise Giraffe::Error, "not paused" }
    assert_raises(Giraffe::Error) { request.once(run_id, admit: refuse) { flunk "must not run" } }
    assert_equal run_id, request.once(run_id, admit: -> {}) { run_id }
  end
end
