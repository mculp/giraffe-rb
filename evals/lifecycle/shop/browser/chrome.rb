# frozen_string_literal: true

require "fileutils"
require "tmpdir"

module Browser
  # A document as Chrome gets it here: a file, which may read the other files it names.
  class Page
    def open(document)
      Dir.mktmpdir("browser-check-") do |directory|
        path = File.join(directory, "page.html")
        File.write(path, document)
        yield "file://#{path}", ["--allow-file-access-from-files"]
      end
    end
  end

  # Has headless Chrome open a document and hands back what it became, or a picture of it.
  class Chrome
    NAMES = %w[google-chrome google-chrome-stable chromium chromium-browser].freeze
    MAC = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    FLAGS = %w[--headless=new --disable-gpu --no-first-run --disable-background-networking --disable-component-update
               --disable-sync --hide-scrollbars --virtual-time-budget=4000].freeze
    TIMEOUT = 30

    def self.path
      found = NAMES.flat_map { |name| ENV.fetch("PATH").split(":").map { |directory| File.join(directory, name) } }
      [ENV.fetch("CHROME", nil), *found, MAC].compact.find { |path| File.executable?(path) } or abort("browser-check needs Chrome")
    end

    def initialize(page: Page.new)
      @page = page
    end

    def dom(document) = show(document, "--dump-dom") { |out| out.include?("</html>") }

    def picture(document, path:, width:)
      FileUtils.mkdir_p(File.dirname(path))
      show(document, "--window-size=#{[width, 500].max},780", "--screenshot=#{path}") { File.size?(path) }
    end

    private

    attr_reader :page

    def show(document, *flags, &)
      page.open(document) { |url, needs| launch(url, flags: [*flags, *needs], &) }
    end

    # Chrome can finish its work and never exit, so the work being done is what ends the wait.
    def launch(url, flags:, &)
      Dir.mktmpdir("browser-check-") { |home| wait(spawn(url, home: home, flags: flags), out: File.join(home, "out"), &) }
    end

    def spawn(url, home:, flags:)
      # Chrome refuses to start as root with its own sandbox, which is how a container runs it.
      flags += ["--no-sandbox"] if Process.uid.zero?
      Process.spawn(self.class.path, *FLAGS, *flags, "--user-data-dir=#{home}/profile", url, out: "#{home}/out", err: File::NULL, pgroup: true)
    end

    def wait(pid, out:)
      deadline = now + TIMEOUT
      sleep 0.05 until yield(File.read(out)) || Process.wait(pid, Process::WNOHANG) || now > deadline
      File.read(out)
    ensure
      stop(pid)
    end

    # macOS says EPERM, not ESRCH, about a group whose processes have all ended.
    def stop(pid)
      Process.kill("KILL", -pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    ensure
      Process.detach(pid).join(5)
    end

    def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
