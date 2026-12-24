# frozen_string_literal: true

require "fileutils"
require "json"
require "securerandom"

module Giraffe
  module Eval
    module Lifecycle
      module Chrome
        # Is Chrome on a trial's PATH, as far as the shop's browser check uses it. It leaves the page on the bench's desk and
        # hands over what comes back, so it works in a sandbox where Chrome cannot start.
        class Client
          TICK = 0.05

          def initialize(argv, desk:)
            @argv, @tray = argv, File.join(desk, SecureRandom.hex(8))
          end

          # Fails as Chrome does when it gave nothing, so that nobody takes an error for a page or a picture.
          def call
            ask
            sleep(TICK) until [answer, failure].any? { |path| File.exist?(path) }
            abort("google-chrome: #{File.read(failure)}") if File.exist?(failure)
            picture ? FileUtils.cp(answer, picture) : $stdout.write(File.binread(answer))
          end

          private

          attr_reader :argv, :tray

          # Renamed into place, so that the desk never reads half a request.
          def ask
            Dir.mkdir(tray)
            draft = File.join(tray, "draft.json")
            File.write(draft, JSON.generate("document" => document, "picture" => !picture.nil?, "width" => width))
            File.rename(draft, File.join(tray, "request.json"))
          end

          # The desk opens a copy of the page, so the page says where its styles and scripts are.
          def document
            path = File.expand_path(argv.last.delete_prefix("file://"))
            abort("google-chrome: there is no page at #{argv.last}, and only a file can be opened here") unless File.file?(path)
            File.read(path).sub(/<head[^>]*>|<!doctype[^>]*>|\A/i) { |start| "#{start}<base href=\"file://#{File.dirname(path)}/\">" }
          end

          def answer = File.join(tray, "answer")
          def failure = File.join(tray, "failure")
          def picture = option("screenshot")
          def width = option("window-size").to_i
          def option(name) = argv.find { |flag| flag.start_with?("--#{name}=") }&.split("=", 2)&.last
        end
      end
    end
  end
end
