# frozen_string_literal: true

module PrGraph
  module Contracts
    class TemperText
      REGISTER_CHARS = 4_000
      TITLE_CHARS = 200
      FENCE = "temper-register"

      # Temper titles and bodies land in lane prompts. A title stays on one line, and a register cannot close its fence.
      def line(text)
        flat = text.to_s.gsub(/[[:cntrl:][:space:]\p{Cf}]+/, " ").strip
        flat.length > TITLE_CHARS ? "#{flat[0, TITLE_CHARS]}..." : flat
      end

      def clip(text)
        return "" if text.nil?

        text = text.gsub(/[^\P{Cc}\n\t]|\p{Cf}/, "").gsub(%r{<\s*/?\s*#{FENCE}}i, "[#{FENCE}]")
        text.length > REGISTER_CHARS ? "#{text[0, REGISTER_CHARS]}\n(truncated)" : text
      end
    end
  end
end
