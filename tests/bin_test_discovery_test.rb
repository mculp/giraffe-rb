# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "rbconfig"
require "tmpdir"
require "fileutils"
require "open3"
require_relative "../lib/giraffe/backends"
require_relative "support/core_process_fixture"
require_relative "support/core_test_project"

class TemperBackoffTest < Minitest::Test

  class RecordingClock
    attr_reader :delays

    def initialize = @delays = []
    def sleep(delay) = delays << delay
  end

  class FailingCli
    def call(*) = raise(PrGraph::TemperCli::Error, "boom")
  end

  def test_reader_records_each_backoff_delay_and_mirror_records_none
    waited = record_reader_and_mirror_backoffs
    assert_equal [1, 5, 25], waited[:reader]
    assert_equal [], waited[:mirror]
  end

  private def record_reader_and_mirror_backoffs
    waited = {mirror: [], reader: []}
    reader = failing_temper(sleeper: ->(delay) { waited[:reader] << delay })
    mirror = failing_temper(backoff: [], sleeper: ->(delay) { waited[:mirror] << delay })
    [reader, mirror].each { |backend| assert_raises(PrGraph::Store::Error) { backend.holds_run? } }
    waited
  end

  private def failing_temper(**options)
    Giraffe::Backends::Temper.new(context: "+t/runs", run_id: "r1", ticket: "T-1", cli: FailingCli.new, **options)
  end

  def test_a_temper_without_a_sleeper_uses_the_real_sleep_with_the_default_backoff
    clock = RecordingClock.new
    backend = Giraffe::Backends::Temper.new(context: "+t/runs", run_id: "r1", ticket: "T-1", cli: FailingCli.new, clock: clock)
    assert_raises(PrGraph::Store::Error) { backend.holds_run? }
    assert_equal [1, 5, 25], clock.delays
  end

  def test_readers_accept_a_sleeper
    Giraffe::Backends::Temper.reader({"context" => "+t/runs"}, run_id: "r1", ticket: "T-1", sleeper: ->(_d) {})
    Giraffe::Backends.method(:reader).parameters.then { |params| assert_includes params, [:key, :sleeper] }
    Giraffe::Backends::Sqlite.method(:reader).parameters.then { |params| assert_includes params, [:key, :sleeper] }
  end
end

# Use a disposable engine so a regression cannot launch the real suite recursively.
class BinTestPathTest < Minitest::Test
  include CoreTestProject

  PROBE = <<~'RUBY'
    abort "wrong checkout" unless Giraffe::Sandbox::ToolEnv::ROOT == Dir.pwd
    config = {"sandbox_checks" => RUBY_PLATFORM.include?("darwin"), "check_timeout" => 10, "check_env" => {"GIRAFFE_RUN_SUITE" => "1"}}
    commands = [[File.join(Dir.pwd, "bin/test")], %w[test], %w[env test], %w[test -f bin/test],
                ["sh", "-c", 'PATH="./tests:$PATH" env test -f missing'],
                ["sh", "-c", 'PATH="./tests:$PATH" env test -f bin/test'],
                ["sh", "-c", 'PATH="$GIRAFFE_ROOT/bin:./tools:$PATH" env test -f missing']]
    puts JSON.generate(Giraffe::Checks.new(config).run(Dir.pwd, commands: commands))
  RUBY

  def test_explicit_suite_and_external_test_share_the_same_check_environment
    suite, *utilities = Dir.mktmpdir("engine path ") { |dir| run_checks(dir) }
    assert_equal 0, suite["exit_code"], suite["excerpt"]
    assert_includes suite["excerpt"], "RAN_ORPHAN"
    assert_equal [1, 1, 0, 1, 0, 42], utilities.map { |result| result["exit_code"] }
    assert_equal [""], utilities.map { |result| result["excerpt"] }.uniq
  end

  private def run_checks(dir)
    prepare_engine(dir)
    out, err, status = Open3.capture3(RbConfig.ruby, "-Ilib", "-rgiraffe/checks", "-e", PROBE, chdir: dir)
    assert status.success?, err
    JSON.parse(out)
  end

  private def prepare_engine(dir)
    prepare(dir, files: {"tests/orphan_test.rb" => "puts 'RAN_ORPHAN'\n", "tools/test" => "#!/bin/sh\nexit 42\n"})
    File.chmod(0o755, File.join(dir, "tools/test"))
    FileUtils.cp_r(%w[lib scripts].map { |path| File.join(ROOT, path) }, dir)
  end
end

class BinTestDiscoveryTest < Minitest::Test
  include CoreTestProject

  def test_bin_test_lists_each_executed_file_and_a_total_count
    scripts = {"tests/support/core_probe_test.rb" => "abort 'support fixture executed'\n"}
    out, status = scratch(orphan: "puts 'RAN_ORPHAN'\n", extra: scripts)
    assert status.success?, out
    assert_discovery_output(out)
  end

  private def assert_discovery_output(out)
    assert_each_discovered_header_once(out: out)
    refute_match(%r{^== tests/(wrapped|inner)_test\.rb$}, out)
    assert_match(/Ran 4 suites in \d+s\./, out)
  end

  private def assert_each_discovered_header_once(out:)
    %w[tests/wrapped_test.sh tests/orphan_test.rb evals/grade_test.py evals/build/grade_test.py].each do |file|
      assert_equal 1, out.scan(/^== #{Regexp.escape(file)}$/).size, out
    end
  end

  def test_bin_test_does_not_double_run_a_file_a_shell_test_wraps
    out, status = scratch(orphan: "puts 'RAN_ORPHAN'\n", observer: true)
    assert status.success?, out
    assert_equal 1, out.scan("RAN_OBSERVER").size
    refute_includes out, "== tests/observer_artifact_test.rb"
  end

  def test_bin_test_runs_an_unwrapped_file_once_and_never_runs_a_wrapped_one_twice
    out, status = scratch(orphan: "puts 'RAN_ORPHAN'\n")
    assert status.success?, out
    assert_equal 1, out.scan("RAN_ORPHAN").size
    assert_equal 1, out.scan("RAN_WRAPPED").size
    assert_equal 1, out.scan("RAN_INNER").size
  end

  def test_bin_test_fails_when_an_unwrapped_file_fails
    out, status = scratch(orphan: "exit 1\n")
    refute status.success?
    assert_includes out, "FAILED: tests/orphan_test.rb"
  end

  def test_bin_test_fails_when_nothing_is_discovered
    out, status = scratch(orphan: nil, wrapped: false)
    refute status.success?
    assert_includes out, "No tests discovered"
  end

  def test_bin_test_prints_suites_in_discovery_order_whatever_the_job_count
    %w[1 4].each do |jobs|
      assert_print_order(jobs: jobs)
    end
  end

  private def assert_print_order(jobs:)
    out, status = scratch(orphan: "puts 'RAN_ORPHAN'\n", jobs: jobs)
    assert status.success?, out
    headers = out.scan(/^== (\S+)$/).flatten
    assert_equal %w[tests/wrapped_test.sh tests/orphan_test.rb evals/grade_test.py evals/build/grade_test.py], headers
    assert_match(/== tests\/orphan_test\.rb\nRAN_ORPHAN\n/, out)
  end
end

class BinTestSchedulingTest < Minitest::Test
  include CoreTestProject

  def test_bin_test_runs_suites_in_parallel_when_jobs_allow_and_serially_at_one
    Dir.mktmpdir("gir81-barrier") { |dir| verify_parallel_suites(dir) }
    Dir.mktmpdir("gir81-serial") { |dir| assert_serial_lock(serial_suite: serial_lock_script, dir: dir) }
  end

  private def verify_parallel_suites(dir)
    names = %w[orphan slow_a slow_b]
    assert_parallel_barrier(barrier_suite: parallel_barrier_script(names: names), dir: dir, names: names)
  end

  PARALLEL_BARRIER_SCRIPT = ->(name:, names:) { <<~RUBY }
        dir = ENV.fetch("BARRIER_DIR")
        File.write(File.join(dir, "#{name}.arrived"), Process.pid.to_s)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
        expected = #{names.inspect}.map { |n| File.join(dir, "\#{n}.arrived") }
        sleep 0.02 until expected.all? { |p| File.exist?(p) } || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        abort "barrier timeout: suites did not run concurrently" unless expected.all? { |p| File.exist?(p) }
        puts "BARRIER_MET:#{name}"
      RUBY

  private def parallel_barrier_script(names:)
    lambda do |name|
      PARALLEL_BARRIER_SCRIPT.call(name: name, names: names)
    end
  end

  private def assert_parallel_barrier(barrier_suite:, dir:, names:)
    out, status = scratch(orphan: barrier_suite.call("orphan"), jobs: "4", env: {"BARRIER_DIR" => dir},
                          extra: {"tests/slow_a_test.rb" => barrier_suite.call("slow_a"),
                                  "tests/slow_b_test.rb" => barrier_suite.call("slow_b")})
    assert status.success?, out
    names.each { |name| assert_includes out, "BARRIER_MET:#{name}" }
  end

  SERIAL_LOCK_SCRIPT = ->(name:) { <<~RUBY }
        dir = ENV.fetch("SERIAL_DIR")
        lock = File.join(dir, "active")
        begin
          File.open(lock, File::CREAT | File::EXCL | File::WRONLY) { |f| f.write("#{name}") }
        rescue Errno::EEXIST
          abort "overlap detected under GIRAFFE_TEST_JOBS=1 while starting #{name}"
        end
        begin
          File.open(File.join(dir, "events.log"), "a") { |f| f.puts("start:#{name}") }
          sleep 0.05
          File.open(File.join(dir, "events.log"), "a") { |f| f.puts("end:#{name}") }
        ensure
          File.delete(lock) if File.exist?(lock)
        end
      RUBY

  private def serial_lock_script
    lambda do |name|
      SERIAL_LOCK_SCRIPT.call(name: name)
    end
  end

  private def assert_serial_lock(serial_suite:, dir:)
    out, status = scratch(orphan: serial_suite.call("orphan"), jobs: "1", env: {"SERIAL_DIR" => dir},
                          extra: {"tests/slow_a_test.rb" => serial_suite.call("slow_a"),
                                  "tests/slow_b_test.rb" => serial_suite.call("slow_b")})
    assert status.success?, out
    assert_serial_events(File.readlines(File.join(dir, "events.log"), chomp: true))
  end

  private def assert_serial_events(events)
    assert_equal 6, events.size, events.inspect
    events.each_slice(2) do |started, ended|
      assert_equal started.sub("start:", ""), ended.sub("end:", ""), "suites overlapped: #{events.inspect}"
    end
  end

  def test_bin_test_work_queue_starts_queued_suites_while_oldest_worker_is_still_running
    Dir.mktmpdir("gir81-queue") do |dir|
      blocker = QUEUED_BLOCKER_SCRIPT
      extra = queued_worker_files(blocker: blocker)
      assert_queue_drains(dir: dir, extra: extra)
    end
  end

  QUEUED_BLOCKER_SCRIPT = <<~RUBY.freeze
      dir = ENV.fetch("QUEUE_DIR")
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
      needed = %w[c.done d.done].map { |name| File.join(dir, name) }
      sleep 0.02 until needed.all? { |p| File.exist?(p) } || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      abort "head-of-line blocking: queued suites never ran while oldest worker was active" unless needed.all? { |p| File.exist?(p) }
      puts "BLOCKER_RELEASED"
    RUBY

  private def queued_worker_files(blocker:)
    fast = ->(name) { "File.write(File.join(ENV.fetch('QUEUE_DIR'), '#{name}.done'), 'ok')\nputs 'FAST_#{name}'\n" }
    %w[b c d].to_h { |name| ["tests/#{name}_fast_test.rb", fast.call(name)] }.merge("tests/a_blocker_test.rb" => blocker)
  end

  QUEUE_ORDER = %w[tests/a_blocker_test.rb tests/b_fast_test.rb tests/c_fast_test.rb tests/d_fast_test.rb
                   evals/grade_test.py evals/build/grade_test.py].freeze

  private def assert_queue_drains(dir:, extra:)
    out, status = scratch(orphan: nil, wrapped: false, jobs: "2", env: {"QUEUE_DIR" => dir}, extra: extra)
    assert status.success?, out
    assert_includes out, "BLOCKER_RELEASED"
    headers = out.scan(/^== (\S+)$/).flatten
    assert_equal QUEUE_ORDER, headers
  end
end

class BinTestHarnessWrapperTest < Minitest::Test
  include CoreTestProject

  def test_harness_test_sharding_rejects_invalid_bounds_and_partitions_cleanly
    assert_invalid_shard_refused

    assert_unsharded_harness_runs
  end

  private def assert_invalid_shard_refused
    bad_out, bad_status = Open3.capture2e({"GIRAFFE_TEST_SHARD" => "4/4"}, RbConfig.ruby, "tests/harness_test.rb", chdir: ROOT)
    refute bad_status.success?, "GIRAFFE_TEST_SHARD=4/4 must fail instead of silently running 0 tests"
    assert_match(/ArgumentError.*GIRAFFE_TEST_SHARD/, bad_out)
  end

  private def assert_unsharded_harness_runs
    out, status = Open3.capture2e({"GIRAFFE_TEST_SHARD" => nil}, RbConfig.ruby, "tests/harness_test.rb", "-n",
                                  "test_harness_test_sharding_partitions_methods_preserves_order_and_rejects_invalid_specs",
                                  chdir: ROOT)
    assert status.success?, out
    assert_match(/1 runs, \d+ assertions, 0 failures, 0 errors, 0 skips/, out)
  end

  def test_bin_test_propagates_a_failure_from_a_parallel_worker_and_cleans_up
    Dir.mktmpdir("gir81tmp") do |tmpdir|
      assert_worker_failure_and_cleanup(tmpdir: tmpdir)
    end
  end

  private def assert_worker_failure_and_cleanup(tmpdir:)
    out, status = scratch(orphan: "puts 'BOOM'\nexit 3\n", jobs: "4", env: {"TMPDIR" => tmpdir})
    refute status.success?
    assert_includes out, "FAILED: tests/orphan_test.rb"
    assert_includes out, "BOOM"
    assert_empty Dir.children(tmpdir)
  end

  def test_the_real_harness_wrapper_runs_its_ruby_file_only_through_the_wrapper
    stub = "puts 'RAN_HARNESS'\n"
    wrapper = File.read(File.join(ROOT, "tests/harness_test.sh"))
    [nil, "1", "2"].each do |jobs|
      assert_harness_wrapper_suppresses_direct_run(jobs: jobs, stub: stub, wrapper: wrapper)
    end
  end

  private def assert_harness_wrapper_suppresses_direct_run(jobs:, stub:, wrapper:)
    out, status = scratch(orphan: nil, wrapped: false, jobs: jobs, extra: {"tests/harness_test.rb" => stub, "tests/harness_test.sh" => wrapper})
    assert status.success?, out
    assert_equal 1, out.scan("== tests/harness_test.sh").size
    assert_equal 0, out.scan("== tests/harness_test.rb").size, out
  end
end

class BinTestSignalCleanupTest < Minitest::Test
  include CoreProcessFixture
  include CoreTestProject

  Paths = Data.define(:work, :tmp, :pids)
  SHARD_SCRIPT = <<~'RUBY_CODE'
    shard = ENV.fetch("GIRAFFE_TEST_SHARD", "0/1").split("/").first
    File.write(File.join(ENV.fetch("PID_DIR"), "shard_#{shard}.pid"), Process.pid.to_s)
    sleep 30
  RUBY_CODE

  def test_bin_test_signal_cleanup_terminates_harness_wrapper_and_shards_without_orphans
    %w[INT TERM].each do |signal|
      Dir.mktmpdir("gir81-sig") { |base| assert_handles_signal(signal, paths: prepare_signal_project(base)) }
    end
  end

  private

  def prepare_signal_project(base)
    paths = Paths.new(*%w[work tmp pids].map { |name| File.join(base, name) })
    FileUtils.mkdir_p(paths.to_h.values)
    wrapper = File.read(File.join(ROOT, "tests/harness_test.sh"))
    prepare(paths.work, files: {"tests/harness_test.rb" => SHARD_SCRIPT, "tests/harness_test.sh" => wrapper})
    paths
  end

  def spawn_test_runner(paths)
    env = {"GIRAFFE_TEST_JOBS" => "2", "TMPDIR" => paths.tmp, "PID_DIR" => paths.pids}
    # Background workers can inherit SIGINT ignored, which non-interactive Bash cannot trap.
    launcher = 'Signal.trap("INT", "DEFAULT"); Signal.trap("TERM", "DEFAULT"); exec("bash", "bin/test")'
    Process.spawn(env, RbConfig.ruby, "-e", launcher, chdir: paths.work, pgroup: true, [:out, :err] => File::NULL)
  end

  def assert_handles_signal(signal, paths:)
    pid = spawn_test_runner(paths)
    shard_pids = read_shard_pids(paths.pids, signal: signal)
    assert_signal_cleanup(pid, shards: shard_pids, paths: paths, signal: signal)
  ensure
    clean_processes(pid, shards: shard_pids || []) if pid
  end

  def assert_signal_cleanup(pid, shards:, paths:, signal:)
    signal_runner(pid, signal: signal)
    assert_shards_cleaned_up(shards, paths: paths, signal: signal)
  end

  def read_shard_pids(directory, signal:)
    expected = %w[shard_0.pid shard_1.pid].map { |name| File.join(directory, name) }
    poll_until(timeout: 5) { expected.all? { |path| File.exist?(path) && !File.read(path).strip.empty? } }
    assert expected.all? { |path| File.exist?(path) }, "shards never started for SIG#{signal}"
    expected.map { |path| Integer(File.read(path).strip) }
  end

  def signal_runner(pid, signal:)
    Process.kill(signal, signal == "INT" ? -pid : pid)
    reaped = poll_until(timeout: 5) { Process.waitpid2(pid, Process::WNOHANG) }
    refute_nil reaped, "bin/test did not exit after SIG#{signal}"
    refute reaped.last.success?, "expected non-zero exit after SIG#{signal}"
  end

  def assert_shards_cleaned_up(shard_pids, paths:, signal:)
    poll_until(timeout: 2) { shard_pids.none? { |pid| pid_alive?(pid) } }
    alive = shard_pids.select { |pid| pid_alive?(pid) }
    assert_empty alive, "orphaned harness shard PIDs survived SIG#{signal}: #{alive.inspect}"
    assert_empty Dir.children(paths.tmp), "temp directories leaked after SIG#{signal}: #{Dir.children(paths.tmp).inspect}"
  end

  def clean_processes(pid, shards:)
    Process.kill("KILL", -pid) rescue nil
    Process.waitpid(pid) rescue nil
    shards.each { |shard| Process.kill("KILL", shard) rescue nil }
  end
end
