# frozen_string_literal: true

require_relative "cleanup"

module PrGraph
  module Seed
    class Manifest
      def initialize(contract, clock:)
        @contract, @clock = contract, clock
      end

      def for_plan(plan, script:) = PlanManifest.new(plan, script: script, contract: contract, clock: clock)

      private

      attr_reader :contract, :clock
    end

    class PlanManifest
      attr_reader :plan, :script

      def initialize(plan, script:, contract:, clock:)
        @plan, @script, @contract, @clock = plan, script, contract, clock
      end

      def sha = @sha ||= Digest::SHA256.hexdigest(script)
      def no_op? = contract.active_scenarios(plan).empty?
      def initial = build(no_op? ? "no_op" : "prepared")
      def running(command) = build("running", runner: InvocationRecord.new(command, count: 1))

      def result(receipt)
        remote = RemoteResult.new(receipt.stdout).read
        return uncertain(receipt) unless remote
        validate_remote!(remote)
        manifest = remote.merge("script_sha256" => sha, "runner" => runner(receipt).to_h)
        receipt.exit_status != 0 && remote["status"] == "succeeded" ? Cleanup.unconfirmed_success(manifest) : manifest
      end

      def uncertain(receipt, error: nil)
        message = error ? error.message : runner_failure(receipt.exit_status)
        build("uncertain", runner: runner(receipt), error: self.class.error_record(error ? error.class.name : "RunnerFailure", message: message),
              cleanup: Cleanup.unknown)
      end

      def self.error_record(klass, message:)
        {"class" => klass.to_s, "message" => message.to_s.lines.first.to_s.chomp}
      end

      private

      attr_reader :contract, :clock

      def runner(receipt) = InvocationRecord.new(receipt.command, receipt: receipt, count: 1)

      def runner_failure(status)
        return "runner returned no exit status or structured manifest" if status.nil?
        "runner exited #{status} without a structured manifest"
      end

      def validate_remote!(remote)
        return if remote.values_at("run_id", "candidate_sha", "target") == plan.values_at("run_id", "candidate_sha", "target")
        raise SeedContract::SeedError, "remote seed result identity does not match the approved plan"
      end

      def build(status, runner: InvocationRecord.new([]), error: nil, cleanup: Cleanup.none)
        {"schema_version" => 1, "run_id" => plan.fetch("run_id"), "candidate_sha" => plan.fetch("candidate_sha"),
         "target" => plan.fetch("target"), "script_sha256" => sha, "status" => status, "observed_at" => clock.call.utc.iso8601(6),
         "runner" => runner.to_h, "scenarios" => plan.fetch("scenarios").map { |scenario| scenario_record(scenario) },
         "cleanup" => cleanup, "error" => error}
      end

      def scenario_record(scenario)
        id = scenario.fetch("id")
        {"id" => id, "description" => scenario.fetch("description"),
         "idempotency_key" => contract.stable_key(plan.fetch("run_id"), scenario_id: id, label: "scenario"),
         "status" => scenario["ruby"] ? "pending" : "skipped", "mutations" => []}
      end
    end

    class RemoteResult
      def initialize(stdout) = @stdout = stdout

      def read
        line = stdout.lines.reverse.find { |candidate| candidate.start_with?(SeedRuntime::RESULT_MARKER) }
        validate(JSON.parse(line.delete_prefix(SeedRuntime::RESULT_MARKER))) if line
      rescue JSON::ParserError => error
        raise SeedContract::SeedError, "remote seed result is invalid JSON: #{error.message}"
      end

      private

      attr_reader :stdout

      def validate(parsed)
        raise SeedContract::SeedError, "remote seed result must be a JSON object" unless parsed.is_a?(Hash)
        missing, unknown = SeedRuntime::REMOTE_KEYS - parsed.keys, parsed.keys - SeedRuntime::REMOTE_KEYS
        raise SeedContract::SeedError, "remote seed result missing field(s): #{missing.join(', ')}" if missing.any?
        raise SeedContract::SeedError, "remote seed result has unknown field(s): #{unknown.join(', ')}" if unknown.any?
        parsed
      end
    end
  end
end
