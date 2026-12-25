# frozen_string_literal: true

require "securerandom"
require "socket"
require "uri"

module Giraffe
  module Eval
    module Lifecycle
      module Chrome
        # Stands between a page and the machine that Chrome runs on, because an arm writes the page and Chrome runs outside
        # the arm's sandbox. The page comes from an address, so Chrome opens no file for it. Chrome has this fence for its
        # proxy, so it asks nobody else, on the network or on this machine. The fence asks for each file through the tray,
        # where whoever opened the page hands it over if their own sandbox lets them read it.
        class Fence
          ORIGIN = "http://localhost"
          PAGE = "#{ORIGIN}/".freeze
          # Chrome takes two ways round a proxy: straight to this machine's own servers, and over UDP for a call.
          NO_WAY_ROUND = %w[--proxy-bypass-list=<-loopback> --webrtc-ip-handling-policy=disable_non_proxied_udp].freeze
          TICK = 0.02
          # Seconds to wait for a file, for when whoever opened the page is gone.
          PATIENCE = 10
          TYPES = {".html" => "text/html", ".css" => "text/css", ".js" => "text/javascript", ".mjs" => "text/javascript", ".json" => "application/json",
                   ".svg" => "image/svg+xml", ".png" => "image/png", ".jpg" => "image/jpeg", ".gif" => "image/gif", ".webp" => "image/webp"}.freeze

          def initialize(tray)
            @tray, @threads = tray, []
          end

          # Yields where Chrome finds the document, and the flags that keep Chrome behind the fence.
          def open(document)
            @document, server = document.gsub("file://", ORIGIN), TCPServer.new("127.0.0.1", 0)
            threads << Thread.new { loop { receive(server.accept) } }
            yield PAGE, ["--proxy-server=127.0.0.1:#{server.addr[1]}", *NO_WAY_ROUND]
          ensure
            close(server)
          end

          private

          attr_reader :tray, :threads, :document

          def close(server)
            threads.each(&:kill)
            server&.close
          end

          # Chrome can open a connection long before it asks for anything, so each has a thread of its own.
          def receive(socket) = threads << Thread.new { answer(socket) }

          def answer(socket)
            socket.write(response(asked(socket)))
          rescue SystemCallError, IOError
            nil
          ensure
            socket.close
          end

          def asked(socket)
            line = socket.gets.to_s
            nil until socket.gets.to_s.strip.empty?
            line.split[1].to_s.sub(/[?#].*/, "")
          end

          def response(address)
            body = address == PAGE ? document : file(address)
            head = body ? "200 OK\r\nContent-Type: #{type(address)}" : "404 Not Found"
            "HTTP/1.1 #{head}\r\nContent-Length: #{body.to_s.bytesize}\r\nConnection: close\r\n\r\n".b << body.to_s.b
          end

          def type(address) = address == PAGE ? "text/html" : TYPES.fetch(File.extname(address), "application/octet-stream")

          def file(address)
            return unless address.start_with?(PAGE)
            slip = File.join(tray, SecureRandom.hex(8))
            ask(slip, path: URI.decode_uri_component(address.delete_prefix(ORIGIN)))
            File.binread("#{slip}.found") if File.exist?("#{slip}.found")
          end

          # Renamed into place, so that nobody reads half a name.
          def ask(slip, path:)
            File.write("#{slip}.draft", path)
            File.rename("#{slip}.draft", "#{slip}.wanted")
            late = now + PATIENCE
            sleep(TICK) until %w[found missing].any? { |answer| File.exist?("#{slip}.#{answer}") } || now > late
          end

          def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        end
      end
    end
  end
end
