# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "socket"
require "tmpdir"
require "zlib"
require_relative "fixtures/screens/fit_check"

class OrcaPreviewTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  def test_screenshot_uses_the_requested_panel_viewport
    skip "Chrome is required" unless ScreenFit.chrome
    skip "Node is required" unless ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).any? { |dir| File.executable?(File.join(dir, "node")) }

    Dir.mktmpdir("giraffe-preview-test-") do |dir|
      require_profile_socket(dir)
      screenshot = File.join(dir, "preview.png")
      _, errors, cli = Open3.capture3("node", "scripts/orca_preview.mjs", "--width", "270", "--screenshot", screenshot, chdir: ROOT)
      assert cli.success?, errors
      png = File.binread(screenshot)
      assert_equal "\x89PNG\r\n\x1a\n".b, png.byteslice(0, 8)
      assert_equal [270, 900], png.byteslice(16, 8).unpack("NN")

      # The preview paints a 1px border on both sides. The old 270px image had its
      # left border at x=115 and cropped away the right border.
      pixels = top_pixels(png)
      refute_equal pixels[1], pixels.first, "the left panel border must start at x=0"
      assert_equal pixels.first, pixels.last, "the right panel border must end at x=269"
      refute_equal pixels[-2], pixels.last
    end
  end

  private

  # Read just the top scanline of Chrome's RGB or RGBA PNG. Its upper neighbors
  # are all zero, so each PNG filter reduces to a function of the left byte.
  def top_pixels(png)
    width, _height, depth, color_type, _compression, _filter, interlace = png.byteslice(16, 13).unpack("NNCCCCC")
    assert_equal [8, 0], [depth, interlace]
    channels = {2 => 3, 6 => 4}.fetch(color_type)
    scanline = Zlib::Inflate.inflate(idat(png))
    filter = scanline.getbyte(0)
    pixels = scanline.byteslice(1, width * channels).bytes
    pixels.each_index do |index|
      left = index >= channels ? pixels[index - channels] : 0
      pixels[index] = (pixels[index] + [0, left, 0, left / 2, left].fetch(filter)) & 255
    end
    pixels.each_slice(channels).to_a
  end

  def idat(png)
    compressed = +"".b
    offset = 8
    while offset < png.bytesize
      length, type = png.byteslice(offset, 8).unpack("Na4")
      compressed << png.byteslice(offset + 8, length) if type == "IDAT"
      offset += length + 12
    end
    compressed
  end

  def require_profile_socket(dir)
    UNIXServer.open(File.join(dir, "profile.sock")) {}
  rescue Errno::EPERM, Errno::EACCES
    skip "Chrome profile sockets are unavailable in this sandbox"
  end
end
