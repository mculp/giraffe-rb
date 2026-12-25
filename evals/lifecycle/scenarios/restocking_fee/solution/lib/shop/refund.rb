# frozen_string_literal: true

module Shop
  # What a customer gets back for the lines they return. Opened goods come back at a loss, so they carry a fee.
  class Refund
    RESTOCKING_PERCENT = 15

    def initialize(lines, opened: false)
      @lines, @opened = lines, opened
    end

    # Rounded down to a whole cent, which finance's monthly report relies on.
    def fee_cents = opened ? lines_cents * RESTOCKING_PERCENT / 100 : 0
    def total_cents = lines_cents - fee_cents

    private

    attr_reader :lines, :opened

    def lines_cents = lines.sum(&:total_cents)
  end
end
