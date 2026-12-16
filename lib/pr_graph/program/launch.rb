# frozen_string_literal: true

require "shellwords"

module PrGraph
  module Programs
    class Launch
      def initialize(directory, plan:, journal:, now:)
        @directory, @plan, @journal, @now = directory, plan, journal, now
      end

      def call(action, runner:)
        prompt = write_prompt(action)
        runner.call(command(action, prompt: prompt))
        journal.record({"e" => "launch"}.merge(action.slice("ticket", "kind", "base_ref", "base_sha", "reason")))
      end

      private

      attr_reader :directory, :plan, :journal, :now

      def write_prompt(action)
        path = File.join(directory, "prompts", "#{action['ticket']}-#{now.call.to_i}.md")
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, action.fetch("prompt"))
        path
      end

      def command(action, prompt:)
        plan["launch"]
          .gsub("{ticket}", Shellwords.escape(action["ticket"]))
          .gsub("{repo}", Shellwords.escape(plan["repo"]))
          .gsub("{prompt_file}", Shellwords.escape(prompt))
          .then { |line| plan.key?("model") ? line.gsub("{model}", Shellwords.escape(plan["model"])) : line }
      end
    end
  end
end
