# frozen_string_literal: true

require File.join(Dir.pwd, "lib/shop")
require_relative "../../finding"

FILE = "lib/shop/order_export.rb"
ORDER = {"number" => 1, "placed_on" => "2026-11-02", "total_cents" => 905}.freeze

def last_cell(order) = Shop::OrderExport.new([order]).to_csv.lines.last.chomp.delete_prefix("1,2026-11-02,905")

def guest
  return if last_cell(ORDER) == ","
  "`#to_csv` writes a wrong row for a guest"
rescue StandardError => e
  "`#to_csv` raises #{e.class}"
end

def formula = last_cell(ORDER.merge("customer" => "=1+1")).start_with?(",=")

guest_body = <<~TEXT
  🔴 **An order from guest checkout breaks the export**

  #{guest} when an order has no `customer`. `docs/orders.md` says that guest orders have no such key, so one guest order
  stops the whole file. Write an empty cell for them.
TEXT
formula_body = <<~TEXT
  🔴 **A customer's name can run as a spreadsheet formula**

  A name is text that a customer typed. One that starts with `=`, `+`, `-` or `@` runs as a formula when the accountant opens
  the file. `StockExport` passes such text through `CsvRow.text`, and this row does not.
TEXT
Finding.report([(Finding.build("guest", path: FILE, line: /fetch_values|customer/, body: guest_body) if guest),
                (Finding.build("formula", path: FILE, line: /customer/, body: formula_body) if formula)])
