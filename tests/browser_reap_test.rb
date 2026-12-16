# frozen_string_literal: true

require "minitest/autorun"
require "rbconfig"
require "socket"
require "tmpdir"
require_relative "fixtures/screens/fit_check"

class BrowserReapTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)

  def pid_alive?(pid)
    Process.kill(0, pid)
    true
  rescue Errno::ESRCH
    false
  rescue Errno::EPERM
    true
  end

  def wait_for_file(path, timeout: 5.0)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    until File.exist?(path) && !File.read(path).strip.empty?
      flunk("timed out waiting for #{path}") if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      sleep 0.02
    end
    File.read(path).strip
  end

  def wait_until_dead(pid, timeout: 2.0)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
    while pid_alive?(pid) && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      sleep 0.02
    end
  end

  def write_executable(path, body)
    File.write(path, body)
    File.chmod(0o755, path)
    path
  end

  def test_reaps_lingering_grandchild_on_normal_exit
    Dir.mktmpdir("reap-normal-") do |dir|
      child_pid_file = File.join(dir, "grandchild.pid")
      fake_chrome = write_executable(File.join(dir, "fake_chrome.sh"), <<~SH)
        #!/usr/bin/env bash
        sleep 60 &
        echo $! > "#{child_pid_file}"
        echo "<html>ok</html>"
        exit 0
      SH

      stdout, _stderr, status = ScreenFit.run_chrome([], timeout: 5, binary: fake_chrome)
      assert status.success?
      assert_includes stdout, "<html>ok</html>"

      grandchild_pid = Integer(wait_for_file(child_pid_file))
      wait_until_dead(grandchild_pid)
      refute pid_alive?(grandchild_pid), "lingering browser grandchild #{grandchild_pid} should be reaped on normal exit"
    end
  end

  def test_reaps_sigterm_ignoring_chrome_and_grandchild_on_timeout
    Dir.mktmpdir("reap-timeout-") do |dir|
      browser_pid_file = File.join(dir, "browser.pid")
      child_pid_file = File.join(dir, "grandchild.pid")
      fake_chrome = write_executable(File.join(dir, "stubborn_chrome.sh"), <<~SH)
        #!/usr/bin/env bash
        trap '' TERM
        echo $$ > "#{browser_pid_file}"
        bash -c 'trap "" TERM; exec sleep 60' &
        echo $! > "#{child_pid_file}"
        while true; do sleep 1; done
      SH

      error = assert_raises(ScreenFit::TimeoutError) do
        ScreenFit.run_chrome([], timeout: 1.5, binary: fake_chrome)
      end
      assert_match(/timed out/, error.message)

      browser_pid = Integer(wait_for_file(browser_pid_file))
      grandchild_pid = Integer(wait_for_file(child_pid_file))
      wait_until_dead(browser_pid)
      wait_until_dead(grandchild_pid)
      refute pid_alive?(browser_pid), "timed-out Chrome #{browser_pid} must be reaped via SIGKILL fallback"
      refute pid_alive?(grandchild_pid), "timed-out grandchild #{grandchild_pid} must be reaped via SIGKILL fallback"
    end
  end

  def test_orca_panel_helper_reaps_chrome_and_temp_profile_on_sigterm
    Dir.mktmpdir("reap-signal-") do |dir|
      info_file = File.join(dir, "chrome.info")
      fake_chrome = write_executable(File.join(dir, "hanging_chrome.sh"), <<~SH)
        #!/usr/bin/env bash
        trap '' TERM
        profile=""
        for arg in "$@"; do
          case "$arg" in
            --user-data-dir=*) profile="${arg#--user-data-dir=}" ;;
          esac
        done
        mkdir -p "$profile"
        touch "$profile/SingletonLock"
        bash -c 'trap "" TERM; exec sleep 60' &
        gpid=$!
        printf '%s\\n%s\\n%s\\n' "$$" "$gpid" "$profile" > "#{info_file}"
        while true; do sleep 1; done
      SH

      env = {
        "GIRAFFE_CHROME_BIN" => fake_chrome,
        "GIRAFFE_CHROME_TIMEOUT" => "30"
      }
      helper_pid = Process.spawn(env, "bash", File.join(ROOT, "tests/orca_panel_test.sh"),
                                 chdir: ROOT, out: File::NULL, err: File::NULL)
      lines = wait_for_file(info_file).lines.map(&:strip)
      assert_equal 3, lines.length
      browser_pid = Integer(lines[0])
      grandchild_pid = Integer(lines[1])
      profile_dir = lines[2]
      temp_root = File.dirname(profile_dir)
      assert Dir.exist?(profile_dir), "fake Chrome should have populated the temp profile directory"

      Process.kill("TERM", helper_pid)
      _, _status = Process.wait2(helper_pid)

      wait_until_dead(browser_pid)
      wait_until_dead(grandchild_pid)
      refute pid_alive?(browser_pid), "Chrome process #{browser_pid} survived tests/orca_panel_test.sh termination"
      refute pid_alive?(grandchild_pid), "Chrome grandchild #{grandchild_pid} survived tests/orca_panel_test.sh termination"
      refute Dir.exist?(temp_root), "temp profile directory #{temp_root} should be removed on helper termination"
    ensure
      [browser_pid, grandchild_pid].compact.each do |pid|
        Process.kill("KILL", pid) if pid_alive?(pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
    end
  end

  def test_screen_fit_finishes_capture_and_reports_overflow
    skip "Chrome is required" unless ScreenFit.chrome

    Dir.mktmpdir("reap-screen-fit-") do |dir|
      begin
        UNIXServer.open(File.join(dir, "profile.sock")) {}
      rescue Errno::EPERM, Errno::EACCES
        skip "Chrome profile sockets are unavailable in this sandbox"
      end
      shot = File.join(dir, "screen.png")
      page = '<!doctype html><meta charset="utf-8"><p style="position:absolute;left:310px;white-space:nowrap">Heading ends off screen →</p>'
      rows = ScreenFit.off_screen(page, 320, 568, shot)

      assert_equal ["Heading ends off screen →"], rows.map { |row| row.fetch("text") }
      assert_operator rows.first.fetch("right"), :>, 320
      png = File.binread(shot, 24)
      assert_equal "\x89PNG\r\n\x1a\n".b, png.byteslice(0, 8)
      assert_equal [320, 568], png.byteslice(16, 8).unpack("NN")
    end
  end

  def test_screen_fit_reaps_chrome_and_removes_its_profile_when_the_pipe_stalls
    settings = %w[GIRAFFE_CHROME_BIN GIRAFFE_CHROME_TIMEOUT].to_h { |key| [key, ENV[key]] }
    Dir.mktmpdir("reap-devtools-") do |dir|
      report = File.join(dir, "chrome.info")
      browser = write_executable(File.join(dir, "chrome.sh"), <<~SH)
        #!/usr/bin/env bash
        trap '' TERM
        for arg in "$@"; do
          case "$arg" in
            --user-data-dir=*) profile="${arg#--user-data-dir=}" ;;
          esac
        done
        mkdir -p "$profile"
        bash -c 'trap "" TERM; exec sleep 60' &
        printf '%s\n%s\n%s\n' "$$" "$!" "$profile" > "#{report}"
        while true; do sleep 1; done
      SH
      ENV.update("GIRAFFE_CHROME_BIN" => browser, "GIRAFFE_CHROME_TIMEOUT" => "1.5")

      shot = File.join(dir, "screen.png")
      assert_raises(ScreenFit::TimeoutError) { ScreenFit.off_screen("<p>fits</p>", 320, 568, shot) }
      pid, child_pid, profile = wait_for_file(report).lines.map(&:strip)
      [pid, child_pid].map(&:to_i).each do |process|
        wait_until_dead(process)
        refute pid_alive?(process), "Chrome process #{process} survived the DevTools timeout"
      end
      refute File.exist?(File.dirname(profile)), "the temporary profile should be removed"
      refute File.exist?(shot), "an incomplete capture should leave no screenshot"
    end
  ensure
    ENV.update(settings)
  end
end
