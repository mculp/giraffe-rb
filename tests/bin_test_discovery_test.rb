# frozen_string_literal: true

require "minitest/autorun"
require "rbconfig"
require "tmpdir"
require "fileutils"
require "open3"
require_relative "../lib/giraffe/backends"

class BinTestDiscoveryTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  class FailingCli
    def call(*) = raise(PrGraph::TemperCli::Error, "boom")
  end

  def test_reader_records_each_backoff_delay_and_mirror_records_none
    waited = {mirror: [], reader: []}
    reader = Giraffe::Backends::Temper.new(context: "+t/runs", run_id: "r1", ticket: "T-1", cli: FailingCli.new,
                                           sleeper: ->(delay) { waited[:reader] << delay })
    mirror = Giraffe::Backends::Temper.new(context: "+t/runs", run_id: "r1", ticket: "T-1", cli: FailingCli.new,
                                           backoff: [], sleeper: ->(delay) { waited[:mirror] << delay })
    [reader, mirror].each { |backend| assert_raises(PrGraph::Store::Error) { backend.holds_run? } }
    assert_equal [1, 5, 25], waited[:reader]
    assert_equal [], waited[:mirror]
  end

  def test_a_temper_without_a_sleeper_uses_the_real_sleep_with_the_default_backoff
    slept = []
    backend = Giraffe::Backends::Temper.new(context: "+t/runs", run_id: "r1", ticket: "T-1", cli: FailingCli.new)
    backend.define_singleton_method(:sleep) { |delay| slept << delay }
    assert_raises(PrGraph::Store::Error) { backend.holds_run? }
    assert_equal [1, 5, 25], slept
  end

  def test_bin_test_lists_each_executed_file_and_a_total_count
    out, status = scratch(orphan: "puts 'RAN_ORPHAN'\n")
    assert status.success?, out
    %w[tests/wrapped_test.sh tests/orphan_test.rb evals/grade_test.py evals/build/grade_test.py].each do |file|
      assert_equal 1, out.scan(/^== #{Regexp.escape(file)}$/).size, out
    end
    refute_match(%r{^== tests/(wrapped|inner)_test\.rb$}, out)
    assert_match(/Ran 4 suites in \d+s\./, out)
  end

  def test_bin_test_does_not_double_run_a_file_a_shell_test_wraps
    out, status = scratch(orphan: "puts 'RAN_ORPHAN'\n", observer: true)
    assert status.success?, out
    assert_equal 1, out.scan("RAN_OBSERVER").size
    refute_includes out, "== tests/observer_artifact_test.rb"
  end

  def test_readers_accept_a_sleeper
    Giraffe::Backends::Temper.reader({"context" => "+t/runs"}, run_id: "r1", ticket: "T-1", sleeper: ->(_d) {})
    Giraffe::Backends.method(:reader).parameters.then { |params| assert_includes params, [:key, :sleeper] }
    Giraffe::Backends::Sqlite.method(:reader).parameters.then { |params| assert_includes params, [:key, :sleeper] }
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
      out, status = scratch(orphan: "puts 'RAN_ORPHAN'\n", jobs: jobs)
      assert status.success?, out
      headers = out.scan(/^== (\S+)$/).flatten
      assert_equal %w[tests/wrapped_test.sh tests/orphan_test.rb evals/grade_test.py evals/build/grade_test.py], headers
      assert_match(/== tests\/orphan_test\.rb\nRAN_ORPHAN\n/, out)
    end
  end

  def test_bin_test_runs_suites_in_parallel_when_jobs_allow_and_serially_at_one
    Dir.mktmpdir("gir81-barrier") do |dir|
      names = %w[orphan slow_a slow_b]
      barrier_suite = lambda do |name|
        <<~RUBY
          dir = ENV.fetch("BARRIER_DIR")
          File.write(File.join(dir, "#{name}.arrived"), Process.pid.to_s)
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
          expected = #{names.inspect}.map { |n| File.join(dir, "\#{n}.arrived") }
          sleep 0.02 until expected.all? { |p| File.exist?(p) } || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          abort "barrier timeout: suites did not run concurrently" unless expected.all? { |p| File.exist?(p) }
          puts "BARRIER_MET:#{name}"
        RUBY
      end
      out, status = scratch(orphan: barrier_suite.call("orphan"), jobs: "4", env: {"BARRIER_DIR" => dir},
                            extra: {"tests/slow_a_test.rb" => barrier_suite.call("slow_a"),
                                    "tests/slow_b_test.rb" => barrier_suite.call("slow_b")})
      assert status.success?, out
      names.each { |name| assert_includes out, "BARRIER_MET:#{name}" }
    end

    Dir.mktmpdir("gir81-serial") do |dir|
      serial_suite = lambda do |name|
        <<~RUBY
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
      end
      out, status = scratch(orphan: serial_suite.call("orphan"), jobs: "1", env: {"SERIAL_DIR" => dir},
                            extra: {"tests/slow_a_test.rb" => serial_suite.call("slow_a"),
                                    "tests/slow_b_test.rb" => serial_suite.call("slow_b")})
      assert status.success?, out
      events = File.readlines(File.join(dir, "events.log"), chomp: true)
      assert_equal 6, events.size, events.inspect
      events.each_slice(2) do |started, ended|
        assert_equal started.sub("start:", ""), ended.sub("end:", ""), "suites overlapped: #{events.inspect}"
      end
    end
  end

  def test_bin_test_work_queue_starts_queued_suites_while_oldest_worker_is_still_running
    Dir.mktmpdir("gir81-queue") do |dir|
      blocker = <<~RUBY
        dir = ENV.fetch("QUEUE_DIR")
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
        needed = %w[c.done d.done].map { |name| File.join(dir, name) }
        sleep 0.02 until needed.all? { |p| File.exist?(p) } || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        abort "head-of-line blocking: queued suites never ran while oldest worker was active" unless needed.all? { |p| File.exist?(p) }
        puts "BLOCKER_RELEASED"
      RUBY
      fast = ->(name) { "File.write(File.join(ENV.fetch('QUEUE_DIR'), '#{name}.done'), 'ok')\nputs 'FAST_#{name}'\n" }
      extra = {
        "tests/a_blocker_test.rb" => blocker,
        "tests/b_fast_test.rb" => fast.call("b"),
        "tests/c_fast_test.rb" => fast.call("c"),
        "tests/d_fast_test.rb" => fast.call("d")
      }
      out, status = scratch(orphan: nil, wrapped: false, jobs: "2", env: {"QUEUE_DIR" => dir}, extra: extra)
      assert status.success?, out
      assert_includes out, "BLOCKER_RELEASED"
      headers = out.scan(/^== (\S+)$/).flatten
      assert_equal %w[tests/a_blocker_test.rb tests/b_fast_test.rb tests/c_fast_test.rb tests/d_fast_test.rb
                      evals/grade_test.py evals/build/grade_test.py], headers
    end
  end

  def test_bin_test_signal_cleanup_terminates_harness_wrapper_and_shards_without_orphans
    %w[INT TERM].each do |signal|
      Dir.mktmpdir("gir81-sig") do |base|
        work = File.join(base, "work")
        tmpdir = File.join(base, "tmp")
        piddir = File.join(base, "pids")
        FileUtils.mkdir_p([work, tmpdir, piddir])
        wrapper = File.read(File.join(ROOT, "tests/harness_test.sh"))
        stub = <<~RUBY
          shard = ENV.fetch("GIRAFFE_TEST_SHARD", "0/1").split("/").first
          File.write(File.join(ENV.fetch("PID_DIR"), "shard_\#{shard}.pid"), Process.pid.to_s)
          sleep 30
        RUBY
        prepare(work, nil, false, false, {"tests/harness_test.rb" => stub, "tests/harness_test.sh" => wrapper})
        env = {"GIRAFFE_TEST_JOBS" => "2", "TMPDIR" => tmpdir, "PID_DIR" => piddir}
        # Restore SIGINT/SIGTERM to DEFAULT before exec: when this test itself runs as a background worker of an outer
        # bin/test, POSIX inherits SIG_IGN for SIGINT, which non-interactive Bash cannot trap.
        launcher = 'Signal.trap("INT", "DEFAULT"); Signal.trap("TERM", "DEFAULT"); exec("bash", "bin/test")'
        pid = Process.spawn(env, RbConfig.ruby, "-e", launcher, chdir: work, pgroup: true, [:out, :err] => File::NULL)
        shard_pids = []
        begin
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
          expected = %w[shard_0.pid shard_1.pid].map { |name| File.join(piddir, name) }
          sleep 0.02 until expected.all? { |p| File.exist?(p) && !File.read(p).strip.empty? } ||
                           Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          assert expected.all? { |p| File.exist?(p) }, "shards never started for SIG#{signal}"
          shard_pids = expected.map { |p| Integer(File.read(p).strip) }

          Process.kill(signal, signal == "INT" ? -pid : pid)
          wait_deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
          reaped = nil
          until reaped || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= wait_deadline
            reaped = Process.waitpid2(pid, Process::WNOHANG)
            sleep 0.02 unless reaped
          end
          refute_nil reaped, "bin/test did not exit after SIG#{signal}"
          refute reaped[1].success?, "expected non-zero exit after SIG#{signal}"

          shard_deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2
          alive = shard_pids.select { |spid| process_alive?(spid) }
          until alive.empty? || Process.clock_gettime(Process::CLOCK_MONOTONIC) >= shard_deadline
            sleep 0.02
            alive = shard_pids.select { |spid| process_alive?(spid) }
          end
          assert_empty alive, "orphaned harness shard PIDs survived SIG#{signal}: #{alive.inspect}"
          assert_empty Dir.children(tmpdir), "temp directories leaked after SIG#{signal}: #{Dir.children(tmpdir).inspect}"
        ensure
          Process.kill("KILL", -pid) rescue nil
          Process.waitpid(pid) rescue nil
          shard_pids.each { |spid| Process.kill("KILL", spid) rescue nil }
        end
      end
    end
  end

  def test_harness_test_sharding_rejects_invalid_bounds_and_partitions_cleanly
    bad_out, bad_status = Open3.capture2e({"GIRAFFE_TEST_SHARD" => "4/4"}, RbConfig.ruby, "tests/harness_test.rb", chdir: ROOT)
    refute bad_status.success?, "GIRAFFE_TEST_SHARD=4/4 must fail instead of silently running 0 tests"
    assert_match(/ArgumentError.*GIRAFFE_TEST_SHARD/, bad_out)

    out, status = Open3.capture2e({"GIRAFFE_TEST_SHARD" => nil}, RbConfig.ruby, "tests/harness_test.rb", "-n",
                                  "test_harness_test_sharding_partitions_methods_preserves_order_and_rejects_invalid_specs",
                                  chdir: ROOT)
    assert status.success?, out
    assert_match(/1 runs, \d+ assertions, 0 failures, 0 errors, 0 skips/, out)
  end

  def test_bin_test_propagates_a_failure_from_a_parallel_worker_and_cleans_up
    Dir.mktmpdir("gir81tmp") do |tmpdir|
      out, status = scratch(orphan: "puts 'BOOM'\nexit 3\n", jobs: "4", env: {"TMPDIR" => tmpdir})
      refute status.success?
      assert_includes out, "FAILED: tests/orphan_test.rb"
      assert_includes out, "BOOM"
      assert_empty Dir.children(tmpdir)
    end
  end

  def test_the_real_harness_wrapper_runs_its_ruby_file_only_through_the_wrapper
    stub = "puts 'RAN_HARNESS'\n"
    wrapper = File.read(File.join(ROOT, "tests/harness_test.sh"))
    [nil, "1", "2"].each do |jobs|
      out, status = scratch(orphan: nil, wrapped: false, jobs: jobs, extra: {"tests/harness_test.rb" => stub, "tests/harness_test.sh" => wrapper})
      assert status.success?, out
      assert_equal 1, out.scan("== tests/harness_test.sh").size
      assert_equal 0, out.scan("== tests/harness_test.rb").size, out
    end
  end

  private

  def process_alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  rescue Errno::EPERM
    true
  end

  def scratch(orphan:, wrapped: true, observer: false, jobs: nil, env: {}, extra: {})
    Dir.mktmpdir("gir81") { |tmp| scratch_in(tmp, orphan, wrapped, observer, jobs, env, extra) }
  end

  def scratch_in(dir, orphan, wrapped, observer, jobs, env, extra)
    env = env.merge("GIRAFFE_TEST_JOBS" => jobs) if jobs
    prepare(dir, orphan, wrapped, observer, extra)
    Open3.capture2e(env, "bash", "bin/test", chdir: dir)
  end

  def prepare(dir, orphan, wrapped, observer, extra)
    FileUtils.mkdir_p(%w[bin tests evals/build].map { |sub| File.join(dir, sub) })
    extra.each { |path, body| File.write(File.join(dir, path), body) }
    FileUtils.cp(File.join(ROOT, "bin/test"), File.join(dir, "bin/test"))
    File.write(File.join(dir, "tests/orphan_test.rb"), orphan) if orphan
    if wrapped
      File.write(File.join(dir, "tests/wrapped_test.sh"), "#!/usr/bin/env bash\nruby tests/wrapped_test.rb\nruby tests/inner_test.rb\n")
      File.write(File.join(dir, "tests/wrapped_test.rb"), "puts 'RAN_WRAPPED'\n")
      File.write(File.join(dir, "tests/inner_test.rb"), "puts 'RAN_INNER'\n")
    end
    if observer
      File.write(File.join(dir, "tests/observer_test.sh"), "#!/usr/bin/env bash\nruby tests/observer_artifact_test.rb\n")
      File.write(File.join(dir, "tests/observer_artifact_test.rb"), "puts 'RAN_OBSERVER'\n")
    end
    %w[evals/grade_test.py evals/build/grade_test.py].each { |py| File.write(File.join(dir, py), "print('ok')\n") }
  end

end
