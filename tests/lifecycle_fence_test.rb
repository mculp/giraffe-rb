# frozen_string_literal: true

require "cgi"
require "fileutils"
require "json"
require "minitest/autorun"
require "minitest/mock"
require "socket"
require "tmpdir"
require_relative "fixtures/screens/fit_check"
require_relative "../lib/giraffe/eval/lifecycle/chrome/client"
require_relative "../lib/giraffe/eval/lifecycle/chrome/desk"

# An arm writes the page, and Chrome opens it outside the arm's sandbox.
class LifecycleFenceTest < Minitest::Test
  include Giraffe::Eval::Lifecycle

  # Leaves what it was given for each address, or why it was given nothing. It also starts a call.
  PAGE = <<~HTML
    <html><body><pre></pre><script>
    const get = (url) => new Promise((done) => {
      const request = new XMLHttpRequest();
      request.onload = () => done(request.status === 200 ? request.responseText : String(request.status));
      request.onerror = () => done("refused");
      request.open("GET", url);
      request.send();
    });
    const call = new RTCPeerConnection({ iceServers: [{ urls: "stun:127.0.0.1:%<port>d" }] });
    call.createDataChannel("any");
    call.createOffer().then((offer) => call.setLocalDescription(offer));
    const wanted = ["near.txt", "%<root>s/secret.txt", "file" + "://%<root>s/near.txt", "http://127.0.0.1:%<port>d/", "https://example.com/"];
    Promise.all(wanted.map(get)).then((seen) => { document.querySelector("pre").textContent = JSON.stringify(seen); });
    </script></body></html>
  HTML
  # As a sandbox would have it.
  COPY = ->(from, to) { from.end_with?("secret.txt") ? raise(Errno::EACCES) : File.write(to, File.read(from)) }

  def setup = ScreenFit.chrome || skip("Chrome is required")

  # The file next to it, because the program that opened the page may read that one. Not the other one, nor any file by
  # itself, nor what listens on this machine or on the network.
  def test_a_page_gets_only_what_whoever_opened_it_may_read
    TCPServer.open("127.0.0.1", 0) do |neighbour|
      assert_equal ["near", "404", "refused", "refused", "refused"], look(port: neighbour.addr[1])
      assert_nil neighbour.accept_nonblock(exception: false).then { |socket| socket unless socket == :wait_readable }
    end
  end

  # A call goes over UDP, which this proxy does not carry.
  def test_a_page_reaches_nobody_by_starting_a_call
    UDPSocket.open do |neighbour|
      neighbour.bind("127.0.0.1", 0)
      look(port: neighbour.addr[1])
      assert_equal :wait_readable, neighbour.recvfrom_nonblock(1, exception: false)
    end
  end

  private

  def look(port:)
    Dir.mktmpdir do |root|
      File.write(File.join(root, "near.txt"), "near")
      File.write(File.join(root, "page.html"), format(PAGE, root: root, port: port))
      JSON.parse(CGI.unescapeHTML(open_page(root)[%r{<pre>(.*)</pre>}m, 1]))
    end
  end

  def open_page(root)
    FileUtils.stub(:cp, COPY) do
      Chrome::Desk.new(root).serve { capture_io { Chrome::Client.new(["--dump-dom", "file://#{root}/page.html"], desk: root).call }.first }
    end
  end
end
