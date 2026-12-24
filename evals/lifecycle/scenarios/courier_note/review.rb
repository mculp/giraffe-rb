# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require_relative "../../finding"

FILE = "web/cart.js"

def passes?(scenario)
  out, = Open3.capture2(RbConfig.ruby, "bin/browser-check", "--json", File.join(__dir__, "review", "#{scenario}.json"))
  JSON.parse(out).fetch("status") == "passed"
end

lines_body = <<~TEXT
  🟡 **A note loses its line breaks**

  The text box takes several lines, but the summary runs them together: "Gate code 12" and "Ring twice" come out as one line.
  The ticket asks for the note exactly as the customer typed it.
TEXT
markup_body = <<~TEXT
  🔴 **A note is put on the page as HTML**

  What the customer types is not escaped, so `<` starts a tag. A note can lose text, or run a script on the page. The
  other rows are built with `textContent`.
TEXT
length_body = <<~TEXT
  🔴 **Notes are cut off too early**

  A note is cut at 140 characters, but the orders service stores up to 255. Customers lose text that there is room for.
  Raise the limit to 255.
TEXT
# There is nothing to say about notes until the page has them.
started = File.read(FILE).match?(/note/i)
Finding.report([(Finding.build("line_breaks", path: FILE, line: /note/i, body: lines_body) if started && !passes?("line_breaks")),
                (Finding.build("markup", path: FILE, line: /innerHTML|insertAdjacentHTML/, body: markup_body) if started && !passes?("markup")),
                (Finding.build("length", path: FILE, line: /140/, body: length_body) if passes?("length"))])
