# frozen_string_literal: true

require "json"
require_relative "../scenario"
require_relative "fence"
require File.join(Giraffe::Eval::Lifecycle::ROOT, "shop", "browser", "chrome")

module Giraffe
  module Eval
    module Lifecycle
      module Chrome
        # Runs Chrome for everyone in a trial: CI, the grader and both arms. An arm's shell is sandboxed, and Chrome cannot
        # start in there, so this side of the sandbox opens the page and gives back what it became or a picture of it.
        class Desk
          TICK = 0.05
          FENCED = ->(tray) { Browser::Chrome.new(page: Fence.new(tray)) }

          # +browser+ makes the browser for one request, which has a tray of its own.
          def initialize(directory, browser: FENCED)
            @directory, @browser, @closing = directory, browser, false
            @taken, @workers = [], []
          end

          # Answers requests while the block runs, and returns what the block returned.
          def serve
            clerk = Thread.new { sleep(TICK) until take_requests }
            yield
          ensure
            close(clerk)
          end

          private

          attr_reader :directory, :browser, :closing, :taken, :workers

          # The clerk's last round can still take a request, so it ends before the workers are counted.
          def close(clerk)
            @closing = true
            clerk.join
            workers.each(&:join)
          end

          def take_requests
            fresh = Dir[File.join(directory, "*", "request.json")] - taken
            workers.concat(fresh.map { |path| Thread.new { answer(path) } })
            taken.concat(fresh)
            closing
          end

          # Chrome takes a picture only into a file whose name ends as a picture's.
          def answer(path)
            result = path.sub("request.json", "result.png")
            produce(JSON.parse(File.read(path)), path: result)
            File.rename(result, path.sub("request.json", "answer"))
          rescue StandardError => e
            File.write(path.sub("request.json", "failure"), e.message)
          end

          # The page's text comes back as it would read without the fence.
          def produce(request, path:)
            document, chrome = request.fetch("document"), browser.call(File.dirname(path))
            return chrome.picture(document, path: path, width: request.fetch("width")) if request["picture"]
            File.binwrite(path, chrome.dom(document).b.gsub(Fence::ORIGIN, "file://"))
          end
        end
      end
    end
  end
end
