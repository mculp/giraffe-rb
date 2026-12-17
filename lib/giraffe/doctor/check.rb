# frozen_string_literal: true

module Giraffe
  class Doctor
    # Builds normalized structured diagnostic check records for CLI and Control consumers.
    module Check
      def self.pass(id, summary:, detail: nil)
        {"id" => id, "status" => "pass", "summary" => summary, "detail" => detail, "fix" => nil}
      end

      def self.warn(id, summary:, detail: nil, fix: nil)
        {"id" => id, "status" => "warn", "summary" => summary, "detail" => detail, "fix" => fix}
      end

      def self.fail(id, summary:, detail: nil, fix: nil)
        {"id" => id, "status" => "fail", "summary" => summary, "detail" => detail, "fix" => fix}
      end
    end
  end
end
