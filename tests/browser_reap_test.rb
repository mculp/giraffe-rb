# frozen_string_literal: true

require "minitest/autorun"
require "rbconfig"
require "socket"
require "tmpdir"
require_relative "fixtures/screens/fit_check"
require_relative "support/core_process_fixture"
require_relative "support/panel_browser"

class BrowserReapTest < Minitest::Test
  include CoreProcessFixture

  def test_reaps_lingering_grandchild_on_normal_exit
    Dir.mktmpdir("reap-normal-") { |dir| assert_normal_browser_reaped(dir) }
  end

  private def assert_normal_browser_reaped(dir)
    child_pid_file = File.join(dir, "grandchild.pid")
    fake_chrome = normal_exit_browser(dir: dir, child_pid_file: child_pid_file)
    assert_successful_browser_output(fake_chrome: fake_chrome)
    assert_normal_exit_reaps_child(child_pid_file: child_pid_file)
  end

  NORMAL_EXIT_BROWSER = ->(child_pid_file:) { <<~SH }
      #!/usr/bin/env bash
      sleep 60 &
      echo $! > "#{child_pid_file}"
      echo "<html>ok</html>"
      exit 0
    SH

  private def normal_exit_browser(dir:, child_pid_file:)
    write_executable(File.join(dir, "fake_chrome.sh"), body: NORMAL_EXIT_BROWSER.call(child_pid_file: child_pid_file))
  end

  private def assert_successful_browser_output(fake_chrome:)
    stdout, _stderr, status = ScreenFit.run_chrome([], timeout: 5, binary: fake_chrome)
    assert status.success?
    assert_includes stdout, "<html>ok</html>"
  end

  private def assert_normal_exit_reaps_child(child_pid_file:)
    grandchild_pid = Integer(wait_for_file(child_pid_file))
    wait_until_dead(grandchild_pid)
    refute pid_alive?(grandchild_pid), "lingering browser grandchild #{grandchild_pid} should be reaped on normal exit"
  end

  def test_reaps_sigterm_ignoring_chrome_and_grandchild_on_timeout
    Dir.mktmpdir("reap-timeout-") { |dir| assert_stubborn_browser_reaped(dir) }
  end

  private def assert_stubborn_browser_reaped(dir)
    browser_pid_file = File.join(dir, "browser.pid")
    child_pid_file = File.join(dir, "grandchild.pid")
    fake_chrome = stubborn_browser(dir: dir, browser_pid_file: browser_pid_file, child_pid_file: child_pid_file)
    assert_browser_times_out(fake_chrome: fake_chrome)
    assert_timed_out_processes_reaped(browser_pid_file: browser_pid_file, child_pid_file: child_pid_file)
  end

  STUBBORN_BROWSER = ->(browser_pid_file:, child_pid_file:) { <<~SH }
      #!/usr/bin/env bash
      trap '' TERM
      echo $$ > "#{browser_pid_file}"
      bash -c 'trap "" TERM; exec sleep 60' &
      echo $! > "#{child_pid_file}"
      while true; do sleep 1; done
    SH

  private def stubborn_browser(dir:, browser_pid_file:, child_pid_file:)
    write_executable(File.join(dir, "stubborn_chrome.sh"), body: STUBBORN_BROWSER.call(browser_pid_file: browser_pid_file, child_pid_file: child_pid_file))
  end

  private def assert_browser_times_out(fake_chrome:)
    error = assert_raises(ScreenFit::TimeoutError) do
      ScreenFit.run_chrome([], timeout: 1.5, binary: fake_chrome)
    end
    assert_match(/timed out/, error.message)
  end

  private def assert_timed_out_processes_reaped(browser_pid_file:, child_pid_file:)
    browser_pid = Integer(wait_for_file(browser_pid_file))
    grandchild_pid = Integer(wait_for_file(child_pid_file))
    [browser_pid, grandchild_pid].each { |pid| wait_until_dead(pid) }
    refute pid_alive?(browser_pid), "timed-out Chrome #{browser_pid} must be reaped via SIGKILL fallback"
    refute pid_alive?(grandchild_pid), "timed-out grandchild #{grandchild_pid} must be reaped via SIGKILL fallback"
  end
end

class PanelBrowserReapTest < Minitest::Test
  include CoreProcessFixture

  def test_orca_panel_helper_reaps_chrome_and_temp_profile_on_sigterm
    Dir.mktmpdir("reap-signal-") { |dir| assert_panel_signal_cleanup(dir) }
  end

  private def assert_panel_signal_cleanup(dir)
    helper_pid, info_file = launch_panel_browser(dir)
    browser_pid, grandchild_pid, temp_root = read_started_browser_processes(info_file: info_file)
    assert_chrome_gone_after_signal(helper_pid, browser_pid: browser_pid, grandchild_pid: grandchild_pid, temp_root: temp_root)
  ensure
    terminate_survivors([browser_pid, grandchild_pid].compact)
  end

  private def launch_panel_browser(dir)
    info_file = File.join(dir, "chrome.info")
    fake_chrome = signal_test_browser(dir: dir, info_file: info_file)
    [start_panel_helper(fake_chrome: fake_chrome), info_file]
  end

  private def assert_chrome_gone_after_signal(helper_pid, browser_pid:, grandchild_pid:, temp_root:)
    signal_helper_and_wait(helper_pid: helper_pid)
    assert_panel_helper_reaped_chrome(browser_pid: browser_pid, grandchild_pid: grandchild_pid, temp_root: temp_root)
  end

  private def terminate_survivors(pids)
    pids.each do |pid|
      Process.kill("KILL", pid) if pid_alive?(pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end
  end

  SIGNAL_TEST_BROWSER = ->(info_file:) { <<~SH }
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

  private def signal_test_browser(dir:, info_file:)
    write_executable(File.join(dir, "hanging_chrome.sh"), body: SIGNAL_TEST_BROWSER.call(info_file: info_file))
  end

  private def start_panel_helper(fake_chrome:)
    env = {"GIRAFFE_CHROME_BIN" => fake_chrome, "GIRAFFE_CHROME_TIMEOUT" => "30"}
    Process.spawn(env, "bash", File.join(ROOT, "tests/orca_panel_test.sh"), chdir: ROOT, out: File::NULL, err: File::NULL)
  end

  private def read_started_browser_processes(info_file:)
    lines = wait_for_file(info_file).lines.map(&:strip)
    assert_equal 3, lines.length
    browser_pid, grandchild_pid, profile_dir = lines
    assert Dir.exist?(profile_dir), "fake Chrome should have populated the temp profile directory"
    [Integer(browser_pid), Integer(grandchild_pid), File.dirname(profile_dir)]
  end

  private def signal_helper_and_wait(helper_pid:)
    Process.kill("TERM", helper_pid)
    _, _status = Process.wait2(helper_pid)
  end

  private def assert_panel_helper_reaped_chrome(browser_pid:, grandchild_pid:, temp_root:)
    wait_until_dead(browser_pid)
    wait_until_dead(grandchild_pid)
    refute pid_alive?(browser_pid), "Chrome process #{browser_pid} survived tests/orca_panel_test.sh termination"
    refute pid_alive?(grandchild_pid), "Chrome grandchild #{grandchild_pid} survived tests/orca_panel_test.sh termination"
    refute Dir.exist?(temp_root), "temp profile directory #{temp_root} should be removed on helper termination"
  end
end

# The panel test's own browser, without the page it loads.
class PanelBrowserTest < Minitest::Test
  include CoreProcessFixture

  # Prints a page as Chrome does, then stays, as Chrome 149 does on macOS.
  LINGERS = "#!/usr/bin/env bash\necho $$ > \"$(dirname \"$0\")/pid\"\necho '<html>ok</html>'\nexec sleep 60\n"
  STALLS = LINGERS.sub("echo '<html>ok</html>'\n", "trap '' TERM\n").sub("exec sleep 60", "while true; do sleep 1; done")
  # Runs the browser from a process of its own, which can then be killed with no chance to clean up.
  HARNESS = 'require ARGV[0]; PanelBrowser.new(ARGV[1], directory: ARGV[2]).dump([], timeout: 30)'

  def test_a_printed_page_ends_a_browser_that_never_exits
    in_browser(LINGERS) { |browser, _| assert_includes browser.dump([], timeout: 10), "ok" }
  end

  def test_a_browser_that_prints_nothing_times_out_and_is_ended
    in_browser(STALLS) { |browser, _| assert_raises(ScreenFit::TimeoutError) { browser.dump([], timeout: 1) } }
  end

  def test_a_browser_that_fails_says_why
    Dir.mktmpdir do |dir|
      browser = write_executable(File.join(dir, "browser"), body: "#!/bin/sh\necho broken >&2\nexit 3\n")
      assert_match(/broken/, assert_raises(PanelBrowser::Failed) { PanelBrowser.new(browser, directory: dir).dump([], timeout: 10) }.message)
    end
  end

  def test_a_test_that_is_killed_outright_leaves_no_browser_or_profile
    in_browser(STALLS) do |_, dir|
      kill_harness(dir)
      assert(poll_until(timeout: 3) { !Dir.exist?(File.join(dir, "profile")) })
    end
  end

  private

  def in_browser(body)
    Dir.mktmpdir("panel-browser-") do |dir|
      binary = write_executable(File.join(dir, "browser"), body: body)
      yield PanelBrowser.new(binary, directory: dir), dir
      assert_ended(Integer(wait_for_file(File.join(dir, "pid"))))
    end
  end

  def assert_ended(pid)
    wait_until_dead(pid)
    refute pid_alive?(pid), "browser #{pid} was left running"
  end

  def kill_harness(dir)
    FileUtils.mkdir_p(File.join(dir, "profile"))
    helper = Process.spawn(RbConfig.ruby, "-e", HARNESS, File.join(ROOT, "tests/support/panel_browser"), File.join(dir, "browser"), dir)
    wait_for_file(File.join(dir, "pid")) && sleep(0.2)
    Process.kill("KILL", helper)
    Process.wait(helper)
  end
end

class BrowserScreenshotTest < Minitest::Test
  include CoreProcessFixture

  def test_screen_fit_finishes_capture_and_reports_overflow
    skip "Chrome is required" unless ScreenFit.chrome
    Dir.mktmpdir("reap-screen-fit-") { |dir| assert_successful_screenshot(dir) }
  end

  private def assert_successful_screenshot(dir)
    check_socket_permissions(dir)
    shot = File.join(dir, "screen.png")
    assert_screen_reports_overflow(shot: shot)
    assert_png_dimensions(shot: shot)
  end

  private def check_socket_permissions(dir)
    UNIXServer.open(File.join(dir, "profile.sock")) {}
  rescue Errno::EPERM, Errno::EACCES
    skip "Chrome profile sockets are unavailable in this sandbox"
  end

  private def assert_screen_reports_overflow(shot:)
    page = '<!doctype html><meta charset="utf-8"><p style="position:absolute;left:310px;white-space:nowrap">Heading ends off screen →</p>'
    rows = ScreenFit.off_screen(page, width: 320, height: 568, picture: shot)

    assert_equal ["Heading ends off screen →"], rows.map { |row| row.fetch("text") }
    assert_operator rows.first.fetch("right"), :>, 320
  end

  private def assert_png_dimensions(shot:)
    png = File.binread(shot, 24)
    assert_equal "\x89PNG\r\n\x1a\n".b, png.byteslice(0, 8)
    assert_equal [320, 568], png.byteslice(16, 8).unpack("NN")
  end

  def test_screen_fit_reaps_chrome_and_removes_its_profile_when_the_pipe_stalls
    settings = ENV.slice("GIRAFFE_CHROME_BIN", "GIRAFFE_CHROME_TIMEOUT")
    Dir.mktmpdir("reap-devtools-") { |dir| assert_stalled_browser_reaped(dir) }
  ensure
    %w[GIRAFFE_CHROME_BIN GIRAFFE_CHROME_TIMEOUT].each { |key| ENV[key] = settings[key] }
  end

  private def assert_stalled_browser_reaped(dir)
    report = File.join(dir, "chrome.info")
    browser = stalled_devtools_browser(dir: dir, report: report)
    ENV.update("GIRAFFE_CHROME_BIN" => browser, "GIRAFFE_CHROME_TIMEOUT" => "1.5")
    assert_stalled_capture_cleaned_up(shot: File.join(dir, "screen.png"), report: report)
  end

  STALLED_DEVTOOLS_BROWSER = ->(report:) { <<~SH }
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

  private def stalled_devtools_browser(dir:, report:)
    write_executable(File.join(dir, "chrome.sh"), body: STALLED_DEVTOOLS_BROWSER.call(report: report))
  end

  private def assert_stalled_capture_cleaned_up(shot:, report:)
    assert_raises(ScreenFit::TimeoutError) { ScreenFit.off_screen("<p>fits</p>", width: 320, height: 568, picture: shot) }
    pid, child_pid, profile = wait_for_file(report).lines.map(&:strip)
    [pid, child_pid].map(&:to_i).each { |process| assert_stalled_process_reaped(process) }
    refute File.exist?(File.dirname(profile)), "the temporary profile should be removed"
    refute File.exist?(shot), "an incomplete capture should leave no screenshot"
  end

  private def assert_stalled_process_reaped(pid)
    wait_until_dead(pid)
    refute pid_alive?(pid), "Chrome process #{pid} survived the DevTools timeout"
  end
end
