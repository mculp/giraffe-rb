# frozen_string_literal: true

module PrGraph
  module Seed
    module RemoteScript
      MARKERS = /        # __GIRAFFE_SEED_COMMENT__|__GIRAFFE_SEED_BASE64__/

      def self.render(encoded_plan, readable_plan:)
        comment = readable_plan.lines.map { |line| "        # #{line}" }.join
        TEMPLATE.gsub(MARKERS) { |marker| marker == "__GIRAFFE_SEED_BASE64__" ? encoded_plan : comment }
      end
    end
  end
end

require_relative "remote_script_template"
