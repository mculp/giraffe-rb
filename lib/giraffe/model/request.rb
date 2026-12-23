# frozen_string_literal: true

require "digest"
require "json"
require_relative "../schema"
require_relative "../runners/task"
require_relative "../scope_guidance"

module Giraffe
  class Model
    # One question for a model: which role, in which attempt and unit of work, about what, and where it may look.
    Request = Data.define(:role, :attempt, :unit, :inputs, :cwd, :writable) do
      def schema = JSON.parse(File.read(File.join(ROOT, "schemas", "#{role}.json"), encoding: Encoding::UTF_8)).tap { |schema| Schema.check!(schema) }
      def instructions = File.read(File.join(ROOT, "prompts", "#{role}.md"), encoding: Encoding::UTF_8)

      # An answer stands for this question, on this commit, given what people have answered so far.
      # A granted turn budget makes a fresh key, so a resumed writer never replays the call that ran out of turns.
      def key(head:, answers:, grant: nil)
        Digest::SHA256.hexdigest(JSON.generate([role, attempt, unit, head, answers, *grant&.then { |turns| [{"extra_turns" => turns}] }]))
      end

      # The batch a writable unit belongs to, as recorded in run state.
      def batch_key = "#{role}:#{attempt}:#{unit}"

      def for_runner(prompt:, budget:)
        Runners::Task.new(step: role, prompt: prompt, schema: schema, cwd: cwd, writable: writable, budget_usd: budget)
      end

      def questions(output:, key:)
        guidance = ScopeGuidance.for_request(role, inputs: inputs)
        output.fetch("questions").each_with_index.map do |text, index|
          {"id" => "#{key[0, 12]}-#{index + 1}", "text" => guidance ? guidance.correct(text) : text, "role" => role, "attempt_id" => attempt}
        end
      end
    end
  end
end
