# frozen_string_literal: true

require "base64"
require "cgi"
require "io/nonblock"
require "json"
require "open3"
require "timeout"
require "tmpdir"
require "uri"

# A screen check of the kind a repository declares, with nothing to install: draws a page on two narrow screens in
# real Chrome, keeps each picture, and fails if any text runs past the screen's edge.
module ScreenFit
  class TimeoutError < StandardError; end

  SCREENS = [[390, 844], [320, 568]].freeze
  CHROMES = ["google-chrome", "google-chrome-stable", "chromium", "chromium-browser"].freeze
  MAC_CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  DEFAULT_TIMEOUT = 60
  REAP_GRACE = 0.25
  REAP_POLL = 0.025

  # A range measures the text itself, which runs on past any box that holds it.
  MEASURE = <<~JS
    (async () => {
      if (document.readyState !== 'complete') await new Promise(resolve => addEventListener('load', resolve, { once: true }));
      const frame = document.querySelector('iframe');
      const doc = frame.contentDocument, off = [];
      await doc.fonts.ready;
      const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT);
      while (walker.nextNode()) {
        const text = walker.currentNode.textContent.trim();
        if (!text) continue;
        const range = doc.createRange(); range.selectNodeContents(walker.currentNode);
        const box = range.getBoundingClientRect();
        if (box.right > frame.clientWidth + .5 || box.left < -.5) off.push({ text, left: Math.round(box.left), right: Math.round(box.right) });
      }
      return off;
    })()
  JS

  # Chrome's pipe keeps the control connection in the child process's private descriptors.
  class DevTools
    def initialize(commands, replies)
      @commands, @replies, @id = commands, replies, 0
      @replies.set_encoding(Encoding::UTF_8)
    end

    def send_command(method, params = {}, session: nil)
      @id += 1
      @commands.write(JSON.generate({id: @id, method: method, params: params, sessionId: session}.compact) + "\0")
      @id
    end

    def call(method, params = {}, session: nil)
      id = send_command(method, params, session: session)
      while (message = @replies.gets("\0"))
        response = JSON.parse(message.delete_suffix("\0"))
        next unless response["id"] == id
        raise "Chrome #{method}: #{response.dig('error', 'message')}" if response["error"]
        return response.fetch("result")
      end
      raise "Chrome closed its DevTools pipe during #{method}"
    end
  end

  module_function

  def chrome
    override = ENV["GIRAFFE_CHROME_BIN"].to_s
    return override if !override.empty? && File.executable?(override)
    return MAC_CHROME if File.executable?(MAC_CHROME)
    CHROMES.find { |name| ENV["PATH"].to_s.split(File::PATH_SEPARATOR).any? { |dir| File.executable?(File.join(dir, name)) } }
  end

  def chrome_timeout
    raw = ENV["GIRAFFE_CHROME_TIMEOUT"].to_s
    value = raw.empty? ? DEFAULT_TIMEOUT : Float(raw)
    value.positive? ? value : DEFAULT_TIMEOUT
  rescue ArgumentError
    DEFAULT_TIMEOUT
  end

  def process_group_alive?(pgid)
    Process.kill(0, -pgid)
    true
  rescue Errno::ESRCH
    false
  rescue Errno::EPERM
    true
  end

  # Stops Chrome and any renderer/GPU/network children in its process group: TERM, a short grace window, then KILL.
  def reap_process_group(pgid, grace: REAP_GRACE)
    return unless pgid && pgid.positive? && process_group_alive?(pgid)

    begin
      Process.kill("TERM", -pgid)
    rescue Errno::ESRCH, Errno::EPERM
      return
    end
    wait_for_group_exit(pgid, grace)
  ensure
    if pgid && pgid.positive? && process_group_alive?(pgid)
      begin
        Process.kill("KILL", -pgid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
      wait_for_group_exit(pgid, REAP_GRACE)
    end
  end

  def wait_for_group_exit(pgid, limit)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + limit
    while process_group_alive?(pgid) && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      sleep REAP_POLL
    end
  end

  # Runs Chrome in its own process group with a hard timeout and guaranteed child-tree reaping on exit, error, timeout, or signal.
  def run_chrome(args, timeout: chrome_timeout, binary: chrome, descriptors: {})
    raise "Chrome not installed" unless binary

    stdout_data = +""
    stderr_data = +""
    status = nil
    pgid = nil
    out_thread = nil
    err_thread = nil
    wait_thr = nil

    Open3.popen3(binary, *args, descriptors.merge(pgroup: true)) do |stdin, stdout, stderr, thr|
      wait_thr = thr
      pgid = thr.pid
      stdin.close
      stdout.set_encoding("UTF-8")
      stderr.set_encoding("UTF-8")
      out_thread = Thread.new { stdout.read }
      err_thread = Thread.new { stderr.read }

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      message = "Chrome timed out after #{timeout}s"
      Timeout.timeout(timeout, TimeoutError, message) { yield } if block_given?
      loop do
        break unless thr.alive?
        raise TimeoutError, message if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        thr.join(0.05)
      end

      status = thr.value
      reap_process_group(pgid)
      stdout_data = out_thread.value.to_s
      stderr_data = err_thread.value.to_s
    ensure
      reap_process_group(pgid)
      begin
        stdin.close unless stdin.closed?
      rescue IOError
        nil
      end
      [out_thread, err_thread].each do |thread|
        next unless thread
        thread.join(0.5)
        thread.kill if thread.alive?
      end
      wait_thr&.join(0.5)
    end

    [stdout_data, stderr_data, status]
  end

  def with_devtools(dir)
    # Chrome's sandbox cannot start inside the harness's check sandbox.
    flags = %W[--headless=new --mute-audio --no-sandbox --disable-gpu --no-first-run --no-default-browser-check
               --user-data-dir=#{File.join(dir, 'profile')} --remote-debugging-pipe about:blank]
    IO.pipe do |command_reader, commands|
      IO.pipe do |replies, reply_writer|
        # Ruby opens pipes nonblocking. Chrome treats EAGAIN on its command reader as a disconnected client.
        command_reader.nonblock = false
        reply_writer.nonblock = false
        result = nil
        _, stderr, status = run_chrome(flags, descriptors: {3 => command_reader, 4 => reply_writer}) do
          command_reader.close
          reply_writer.close
          devtools = DevTools.new(commands, replies)
          result = yield devtools
          devtools.send_command("Browser.close")
        end
        raise "Chrome could not finish the screen check: #{stderr}" unless status.success?
        return result
      end
    end
  end

  def capture(devtools, wrapper, width, height)
    target = devtools.call("Target.createTarget", {url: "about:blank"}).fetch("targetId")
    session = devtools.call("Target.attachToTarget", {targetId: target, flatten: true}).fetch("sessionId")
    devtools.call("Emulation.setDeviceMetricsOverride", {width: width, height: height, deviceScaleFactor: 1, mobile: false}, session: session)
    url = "file://#{URI::DEFAULT_PARSER.escape(wrapper, /[^a-zA-Z0-9\/._~-]/)}"
    navigation = devtools.call("Page.navigate", {url: url}, session: session)
    raise "Chrome could not open the screen check: #{navigation['errorText']}" if navigation["errorText"]
    measured = devtools.call("Runtime.evaluate", {expression: MEASURE, awaitPromise: true, returnByValue: true}, session: session)
    raise "Chrome could not measure the page: #{measured['exceptionDetails']}" if measured["exceptionDetails"]
    png = devtools.call("Page.captureScreenshot", {format: "png"}, session: session).fetch("data")
    [measured.fetch("result").fetch("value"), Base64.strict_decode64(png)]
  end

  # The text off the screen, once a picture of the screen is at `picture`.
  def off_screen(page, width, height, picture)
    Dir.mktmpdir("screen-fit-") do |dir|
      wrapper = File.join(dir, "screen.html")
      File.write(wrapper, %(<!doctype html><meta charset="utf-8"><body style="margin:0"><iframe style="display:block;border:0;width:#{width}px;height:#{height}px" srcdoc="#{CGI.escapeHTML(page)}"></iframe>), encoding: "UTF-8")
      off, png = with_devtools(dir) { |devtools| capture(devtools, wrapper, width, height) }
      File.binwrite(picture, png)
      off
    end
  end

  def check(page_path, shots)
    page = File.read(page_path, encoding: "UTF-8")
    failed = false
    SCREENS.each do |width, height|
      off = off_screen(page, width, height, File.join(shots, "hud-#{width}.png"))
      failed ||= off.any?
      puts(off.empty? ? "ok   at #{width} wide all the text is on the screen" : "FAIL at #{width} wide: #{off.map { |row| "#{row['text'].inspect} ends at #{row['right']}" }.join(', ')}")
    end
    exit(failed ? 1 : 0)
  end
end

ScreenFit.check(ARGV.fetch(0), ARGV.fetch(1)) if $PROGRAM_NAME == __FILE__
