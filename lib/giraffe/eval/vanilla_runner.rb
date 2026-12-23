# frozen_string_literal: true

require_relative "../command"
require_relative "artifacts"
require_relative "vanilla_argv"
require_relative "vanilla_prompt"
require_relative "vanilla_stream"
require_relative "vanilla_transcript"

module Giraffe
  module Eval
    # Runs one plain single-agent (Claude or Codex) trial inside an isolated repository and saves vanilla.jsonl + candidate.patch.
    class VanillaRunner
      GRACE = 30

      def initialize(out_dir:, executor: VanillaStream.new, artifacts: Artifacts.new(out_dir), grace: GRACE)
        @out_dir, @executor, @artifacts, @grace = out_dir, executor, artifacts, grace
      end

      def call(task, settings:, workspace:, name:)
        argv = build_argv(task, settings: settings, repo: workspace.repo)
        request = build_request(argv, settings: settings, repo: workspace.repo, name: name)
        started = now
        result = executor.call(request)
        finish(task, info: {argv: argv, transcript: request.transcript_path, result: result, elapsed: now - started, workspace: workspace, name: name})
      end

      private

      attr_reader :out_dir, :executor, :artifacts, :grace

      def build_argv(task, settings:, repo:)
        prompt = VanillaPrompt.build(task, checks: settings.fetch("checks", []))
        VanillaArgv.new(settings, prompt: prompt, budget_usd: settings.fetch("run_budget_usd"), cwd: repo)
      end

      def build_request(argv, settings:, repo:, name:)
        transcript = File.join(out_dir, "trials", name, "vanilla.jsonl")
        VanillaStream::Request.new(argv: argv.to_a, cwd: repo, env: argv.env, input: argv.input,
                                   transcript_path: transcript, timeout: settings.fetch("max_run_seconds") + grace)
      end

      def finish(task, info:)
        artifacts.keep_vanilla(info[:workspace].repo, name: info[:name], base_sha: task.base_sha)
        parsed = VanillaTranscript.parse_file(info[:transcript], spec: transcript_spec(info))
        {metrics: merge_ending(parsed.metrics, result: info[:result], elapsed: info[:elapsed]),
         trace: parsed.trace, transcript_path: info[:transcript], worktree: info[:workspace].repo}
      end

      def transcript_spec(info)
        VanillaTranscript::Spec.new(runner: info[:argv].runner, model: info[:argv].model,
                                    allowance: info[:argv].budget_usd, repo_dir: info[:workspace].repo)
      end

      def merge_ending(metrics, result:, elapsed:)
        extra = ending_fields(metrics, result: result, elapsed: elapsed)
        metrics.merge(extra).reject { |key, _| key == :usage }
      end

      def ending_fields(metrics, result:, elapsed:)
        base = {wall_seconds: elapsed.round(3)}
        return base.merge(status: "timeout", error: "timeout") if result["timed_out"]
        return base unless !result["status"].to_i.zero? && metrics[:error].nil?
        base.merge(error: Command.tail(result["stderr"].to_s)).merge(metrics[:status] == "completed" ? {status: "failed"} : {})
      end

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
