# frozen_string_literal: true

require "json"
require_relative "../scenario"
require File.join(Giraffe::Eval::Lifecycle::ROOT, "shop", "browser", "chrome")

module Giraffe
  module Eval
    module Lifecycle
      module Chrome
        # Runs Chrome for everyone in a trial: CI, the grader and both arms. An arm's shell is sandboxed, and Chrome cannot
        # start in there, so this side of the sandbox opens the page and gives back what it became or a picture of it.
        class Desk
          TICK = 0.05

          def initialize(directory, browser: Browser::Chrome.new)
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

          # Without an answer the page counts as one that did not finish, which the shop's check reports.
          def answer(path)
            result = path.sub("request.json", "result")
            produce(JSON.parse(File.read(path)), path: result)
            File.rename(result, path.sub("request.json", "answer"))
          rescue SystemCallError, JSON::ParserError => e
            File.write(path.sub("request.json", "answer"), e.message)
          end

          def produce(request, path:)
            document = request.fetch("document")
            request["picture"] ? browser.picture(document, path: path, width: request.fetch("width")) : File.write(path, browser.dom(document))
          end
        end
      end
    end
  end
end
