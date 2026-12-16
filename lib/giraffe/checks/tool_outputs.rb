# frozen_string_literal: true

require "json"
require_relative "excerpt"

module Giraffe
  class Checks
    # Turns a registered tool's captured run into a result. "status" is "ok" for a clean run, "failed" for a
    # nonzero exit and "invalid" for stdout that is not a JSON object naming exactly the declared outputs.
    module ToolOutputs
      def self.result(captured, declared:)
        status = captured["status"]
        excerpt = Excerpt.new(captured["stdout"] + captured["stderr"], exit_code: status).to_s
        return build(status: "failed", exit_code: status, outputs: {}, excerpt: excerpt) unless status.zero?
        outputs, problem = parse(captured["stdout"], declared: declared)
        problem ? build(status: "invalid", exit_code: status, outputs: {}, excerpt: problem) : build(status: "ok", exit_code: status, outputs: outputs, excerpt: excerpt)
      end

      def self.build(status:, exit_code:, outputs:, excerpt:)
        {"status" => status, "exit_code" => exit_code, "outputs" => outputs, "excerpt" => Excerpt.new(excerpt, exit_code: exit_code).to_s}
      end

      # Declared network: false / writes: false that the OS does not enforce, worded for the evidence.
      def self.unenforced_warnings(capabilities)
        names = %w[network writes].select { |name| capabilities[name] == false }
        return [] if names.empty?
        ["capability_unenforced: declared #{names.map { |name| "#{name}: false" }.join(', ')} " \
         "not enforced by an OS sandbox (sandbox_checks is off)"]
      end

      def self.parse(stdout, declared:)
        document = JSON.parse(stdout)
        problem = problem(document, declared: declared)
        problem ? [nil, problem] : [scrub(document), nil]
      rescue JSON::ParserError
        [nil, "Tool output is not valid JSON."]
      end

      def self.scrub(value)
        return PrGraph::ContentScan.redact(value.scrub) if value.is_a?(String)
        return value.map { |item| scrub(item) } if value.is_a?(Array)
        value.is_a?(Hash) ? value.transform_values { |item| scrub(item) } : value
      end

      def self.problem(document, declared:)
        return "Tool output must be a JSON object." unless document.is_a?(Hash)
        names_problem(document.keys, declared: declared) || null_problem(document)
      end

      def self.names_problem(keys, declared:)
        extra = keys - declared
        missing = declared - keys
        return "Tool emitted undeclared output(s): #{extra.join(', ')}." if extra.any?
        "Tool did not emit declared output(s): #{missing.join(', ')}." if missing.any?
      end

      def self.null_problem(document)
        nulls = document.select { |_, value| value.nil? }.keys
        "Tool output(s) must not be null: #{nulls.join(', ')}." if nulls.any?
      end

      private_class_method :parse, :scrub, :problem, :names_problem, :null_problem
    end
  end
end
