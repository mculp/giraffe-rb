# frozen_string_literal: true

require "json"
require "open3"
require_relative "process_group"

module PrGraph
  class TemperCli
    class Error < StandardError; end
    class Failed < Error; end

    TIMEOUT = 60
    CONTEXT_REF = %r{\A(?:[@+][a-z0-9][a-z0-9-]*/[a-z0-9][a-z0-9-]*|\h{8}-\h{4}-\h{4}-\h{4}-\h{12})\z}
    Result = Data.define(:output, :error, :status) do
      def read
        raise Failed, refusal unless status.success?
        JSON.parse(output)
      end

      private

      def refusal
        message = reported_message
        message = error.lines.first.to_s.strip if message.to_s.empty?
        message.to_s.empty? ? "exit #{status.exitstatus}" : message
      end

      def reported_message
        JSON.parse(output)["message"]
      rescue JSON::ParserError, TypeError
        nil
      end
    end

    def call(*args)
      bin = ENV.fetch("PR_GRAPH_TEMPER_BIN", "temper")
      raise Error, "Temper is not installed" unless installed?(bin)

      capture(bin, args: args).read
    rescue JSON::ParserError => error
      raise Failed, error.message
    end

    private

    def installed?(bin)
      return File.executable?(bin) if bin.include?("/")
      ENV.fetch("PATH", "").split(":").any? { |dir| File.executable?(File.join(dir, bin)) }
    end

    def capture(bin, args:)
      Open3.popen3(bin, *args, "--format", "json", pgroup: true) do |stdin, stdout, stderr, wait|
        stdin.close
        collect(wait, output: Thread.new { stdout.read }, error: Thread.new { stderr.read })
      end
    end

    def collect(wait, output:, error:)
      return Result.new(output.value, error.value, wait.value) if wait.join(TIMEOUT)
      ProcessGroup.terminate(wait.pid)
      output.join
      error.join
      raise Error, "Temper did not answer within #{TIMEOUT}s"
    end
  end
end
