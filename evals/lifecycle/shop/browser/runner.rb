# frozen_string_literal: true

require "cgi"
require "json"
require "optparse"
require_relative "chrome"

module Browser
  ROOT = File.expand_path("..", __dir__)

  # One scenario file: a width and the steps to do on the cart page.
  Scenario = Data.define(:name, :width, :steps) do
    def self.read(path) = new(**JSON.parse(File.read(path), symbolize_names: true).slice(:name, :width, :steps))

    # The page in a frame of the scenario's width, because Chrome's own window cannot be as narrow as a phone.
    def document
      <<~HTML
        <!doctype html><meta charset="utf-8"><style>body { margin: 0 } iframe { border: 0; width: #{width}px; height: 780px }</style>
        <iframe src="file://#{ROOT}/web/index.html"></iframe>
        <pre id="result" hidden></pre><script type="application/json" id="steps">#{JSON.generate(steps).gsub('<', '\u003c')}</script>
        <script src="file://#{ROOT}/browser/steps.js"></script>
      HTML
    end

    def slug = name.downcase.gsub(/[^a-z0-9]+/, "-")
  end

  # Runs scenarios and says which passed.
  class Runner
    def initialize(chrome: Chrome.new, shots: nil)
      @chrome, @shots = chrome, shots
    end

    def call(scenario)
      reason = failure(chrome.dom(scenario.document))
      chrome.picture(scenario.document, path: File.join(shots, "#{scenario.slug}.png"), width: scenario.width) if shots
      {"name" => scenario.name, "status" => reason ? "failed" : "passed", "reason" => reason}.compact
    end

    private

    attr_reader :chrome, :shots

    def failure(dom)
      result = dom[%r{<pre id="result"[^>]*>(.+?)</pre>}m, 1] or return "the page did not finish"
      JSON.parse(CGI.unescapeHTML(result))["reason"]
    end
  end

  # The command line.
  class Cli
    def self.call(argv) = new.call(argv)

    def call(argv)
      options, paths = parse(argv)
      paths = Dir[File.join(ROOT, "browser", "*.json")].sort if paths.empty?
      rows = paths.map { |path| Runner.new(shots: options[:shots]).call(Scenario.read(path)) }
      options[:json] ? report(rows) : summarize(rows)
    end

    private

    def summarize(rows)
      rows.each { |row| puts line(row) }
      status(rows) == "passed" ? 0 : 1
    end

    # For a program to read, which finds the failures in the text and not in the exit status.
    def report(rows)
      puts JSON.generate("status" => status(rows), "scenarios" => rows)
      0
    end

    def parse(argv)
      options = {}
      paths = OptionParser.new { |spec| spec.on("--json").on("--shots DIRECTORY") }.parse(argv, into: options)
      [options, paths]
    end

    def status(rows) = rows.all? { |row| row["status"] == "passed" } ? "passed" : "failed"
    def line(row) = "#{row['status'].upcase} #{row['name']}#{": #{row['reason']}" if row['reason']}"
  end
end
