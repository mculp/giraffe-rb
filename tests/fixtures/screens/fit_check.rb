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

  Viewport = Data.define(:width, :height)

  # Chrome receives the DevTools messages on inherited pipe descriptors.
  class DevTools
    def initialize(commands, replies:)
      @commands, @replies, @id = commands, replies, 0
      replies.set_encoding(Encoding::UTF_8)
    end

    def call(method, params: {}, session: nil)
      response = read_reply(send_command(method, params: params, session: session))
      raise "Chrome closed its DevTools pipe during #{method}" unless response
      raise "Chrome #{method}: #{response.dig('error', 'message')}" if response["error"]
      response.fetch("result")
    end

    def close = send_command("Browser.close")

    private

    attr_reader :commands, :replies, :id
    attr_writer :id

    def send_command(method, params: {}, session: nil)
      self.id = id + 1
      commands.write(JSON.generate({id: id, method: method, params: params, sessionId: session}.compact) + "\0")
      id
    end

    def read_reply(request_id)
      while (message = replies.gets("\0"))
        response = JSON.parse(message.delete_suffix("\0"))
        return response if response["id"] == request_id
      end
    end
  end

  class ProcessGroup
    def initialize(pid)
      @pid = pid
    end

    def reap
      return unless alive?
      wait(REAP_GRACE) if signal("TERM")
    ensure
      wait(REAP_GRACE) if alive? && signal("KILL")
    end

    private

    attr_reader :pid

    def alive?
      !!Process.kill(0, -pid)
    rescue Errno::ESRCH
      false
    rescue Errno::EPERM
      true
    end

    def signal(name)
      Process.kill(name, -pid)
    rescue Errno::ESRCH, Errno::EPERM
      false
    end

    def wait(limit)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + limit
      sleep REAP_POLL while alive? && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
    end
  end

  class RunningChrome
    def initialize(waiter, stdin:, stdout:, stderr:)
      @waiter, @stdin = waiter, stdin
      @group = ProcessGroup.new(waiter.pid)
      @outputs = [stdout, stderr].map { |stream| capture(stream) }
    end

    def collect(timeout:, &work)
      stdin.close
      deadline = now + timeout
      Timeout.timeout(timeout, TimeoutError, timeout_message(timeout), &work) if work
      status = wait_for_chrome(deadline, timeout: timeout)
      finish(status)
    end

    def cleanup
      group.reap
      close_input
      outputs.each { |thread| stop_reader(thread) }
      waiter.join(0.5)
    end

    private

    attr_reader :waiter, :stdin, :group, :outputs

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    def timeout_message(timeout) = "Chrome timed out after #{timeout}s"

    def capture(stream)
      stream.set_encoding(Encoding::UTF_8)
      Thread.new { stream.read }
    end

    def wait_for_chrome(deadline, timeout:)
      while waiter.alive?
        raise TimeoutError, timeout_message(timeout) if now >= deadline
        waiter.join(0.05)
      end
      waiter.value
    end

    def finish(status)
      group.reap
      [*outputs.map { |thread| thread.value.to_s }, status]
    end

    def close_input
      stdin.close unless stdin.closed?
    rescue IOError
      nil
    end

    def stop_reader(thread)
      thread.join(0.5)
      thread.kill if thread.alive?
    end
  end

  class ChromeSession
    def initialize(directory)
      @directory = directory
    end

    def with_devtools(&capture)
      IO.pipe do |command_reader, commands|
        IO.pipe do |replies, reply_writer|
          connect(DevTools.new(commands, replies: replies), descriptors: {3 => command_reader, 4 => reply_writer}, &capture)
        end
      end
    end

    private

    attr_reader :directory

    def flags
      # Chrome's sandbox cannot start inside the harness's check sandbox.
      %W[--headless=new --mute-audio --no-sandbox --disable-gpu --no-first-run --no-default-browser-check
         --user-data-dir=#{File.join(directory, 'profile')} --remote-debugging-pipe about:blank]
    end

    def connect(devtools, descriptors:)
      # Chrome treats EAGAIN on its command reader as a disconnected client.
      descriptors.each_value { |pipe| pipe.nonblock = false }
      result, status, stderr = capture_in_chrome(devtools, descriptors: descriptors) { yield devtools }
      raise "Chrome could not finish the screen check: #{stderr}" unless status.success?
      result
    end

    def capture_in_chrome(devtools, descriptors:)
      result = nil
      _, stderr, status = ScreenFit.run_chrome(flags, descriptors: descriptors) do
        result = finish_capture(devtools, descriptors: descriptors) { yield }
      end
      [result, status, stderr]
    end

    def finish_capture(devtools, descriptors:)
      descriptors.each_value(&:close)
      result = yield
      devtools.close
      result
    end
  end

  class Screenshot
    def initialize(viewport)
      @viewport = viewport
    end

    def capture(page, picture:)
      Dir.mktmpdir("screen-fit-") { |dir| capture_in(dir, page: page, picture: picture) }
    end

    private

    attr_reader :viewport

    def capture_in(directory, page:, picture:)
      wrapper = write_wrapper(page, directory: directory)
      rows, png = ChromeSession.new(directory).with_devtools { |devtools| measure(devtools, wrapper: wrapper) }
      File.binwrite(picture, png)
      rows
    end

    def write_wrapper(page, directory:)
      wrapper = File.join(directory, "screen.html")
      File.write(wrapper, %(<!doctype html><meta charset="utf-8"><body style="margin:0"><iframe style="display:block;border:0;width:#{viewport.width}px;height:#{viewport.height}px" srcdoc="#{CGI.escapeHTML(page)}"></iframe>), encoding: "UTF-8")
      wrapper
    end

    def measure(devtools, wrapper:)
      session = open_tab(devtools)
      navigate(devtools, wrapper: wrapper, session: session)
      rows = overflow(devtools, session: session)
      png = devtools.call("Page.captureScreenshot", params: {format: "png"}, session: session).fetch("data")
      [rows, Base64.strict_decode64(png)]
    end

    def open_tab(devtools)
      target = devtools.call("Target.createTarget", params: {url: "about:blank"}).fetch("targetId")
      session = devtools.call("Target.attachToTarget", params: {targetId: target, flatten: true}).fetch("sessionId")
      dimensions = viewport.to_h.merge(deviceScaleFactor: 1, mobile: false)
      devtools.call("Emulation.setDeviceMetricsOverride", params: dimensions, session: session)
      session
    end

    def navigate(devtools, wrapper:, session:)
      url = "file://#{URI::DEFAULT_PARSER.escape(wrapper, /[^a-zA-Z0-9\/._~-]/)}"
      result = devtools.call("Page.navigate", params: {url: url}, session: session)
      raise "Chrome could not open the screen check: #{result['errorText']}" if result["errorText"]
    end

    def overflow(devtools, session:)
      measured = devtools.call("Runtime.evaluate", params: {expression: MEASURE, awaitPromise: true, returnByValue: true}, session: session)
      raise "Chrome could not measure the page: #{measured['exceptionDetails']}" if measured["exceptionDetails"]
      measured.fetch("result").fetch("value")
    end
  end

  class Report
    def initialize(page, shots:)
      @page, @shots = page, shots
    end

    def run
      results = SCREENS.map { |width, height| check(Viewport.new(width: width, height: height)) }
      exit(results.any? ? 1 : 0)
    end

    private

    attr_reader :page, :shots

    def check(viewport)
      path = File.join(shots, "hud-#{viewport.width}.png")
      rows = Screenshot.new(viewport).capture(page, picture: path)
      puts message(rows, width: viewport.width)
      rows.any?
    end

    def message(rows, width:)
      return "ok   at #{width} wide all the text is on the screen" if rows.empty?
      details = rows.map { |row| "#{row['text'].inspect} ends at #{row['right']}" }.join(", ")
      "FAIL at #{width} wide: #{details}"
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

  def run_chrome(args, timeout: chrome_timeout, binary: chrome, descriptors: {}, &work)
    raise "Chrome not installed" unless binary
    Open3.popen3(binary, *args, descriptors.merge(pgroup: true)) do |stdin, stdout, stderr, waiter|
      collect_chrome(RunningChrome.new(waiter, stdin: stdin, stdout: stdout, stderr: stderr), timeout: timeout, &work)
    end
  end

  def collect_chrome(chrome, timeout:, &work)
    chrome.collect(timeout: timeout, &work)
  ensure
    chrome.cleanup
  end
  private_class_method :collect_chrome

  def off_screen(page, width:, height:, picture:)
    Screenshot.new(Viewport.new(width: width, height: height)).capture(page, picture: picture)
  end

  def check(page_path, shots:)
    Report.new(File.read(page_path, encoding: "UTF-8"), shots: shots).run
  end
end

ScreenFit.check(ARGV.fetch(0), shots: ARGV.fetch(1)) if $PROGRAM_NAME == __FILE__
