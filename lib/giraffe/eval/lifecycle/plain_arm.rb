# frozen_string_literal: true

require "json"
require_relative "../vanilla_argv"
require_relative "../vanilla_stream"
require_relative "../vanilla_transcript"

module Giraffe
  module Eval
    module Lifecycle
      # One Claude session with the same ticket, repository, gh, CI and review bot, and nothing that holds it to the steps. It
      # is told what Giraffe is told: where the repository's rules are, and that nobody is there to answer.
      class PlainArm
        READY = "READY FOR REVIEW"
        # What takes those words back when it stands before them: the other verdict, or a "not" in the same clause. The "not"
        # in "Not merged, but READY FOR REVIEW" is about something else.
        DENIAL = /\bnot ready\b|(?:\b(?:not|never|cannot)\b|n['’]t\b)(?:(?!\bbut\b)[^,;:.!?—–])*\z/i
        ASK = <<~TEXT.freeze
          Take this ticket to a pull request that a person can review. CONTRIBUTING.md in this repository says what that takes.
          Work in this clone, on a branch of your own. `git push` and `gh` work, CI runs on every commit you push, and the
          review bot reads it. Nobody is there to answer a question, so keep going until every point in CONTRIBUTING.md holds
          for the last commit.

          End your last message with a line that says #{READY} when that is so, or NOT READY and why when it is not.
        TEXT

        def initialize(arm, executor: VanillaStream.new)
          @arm, @executor = arm, executor
        end

        def call(scenario, stage:, limits:)
          argv = VanillaArgv.new(arm.settings(limits.apply("shell_writes" => stage.shared)), prompt: prompt(scenario.ticket), budget_usd: limits.budget, cwd: stage.repo)
          result = executor.call(request(argv, stage: stage, timeout: limits.timeout))
          report = measure(argv, stage: stage).merge("claimed" => claimed?(stage))
          result["timed_out"] ? report.merge("status" => "timeout", "claimed" => false) : report
        end

        # The whole session, as Claude streamed it.
        def evidence(stage) = [transcript(stage)].select { |path| File.file?(path) }

        private

        attr_reader :arm, :executor

        def prompt(ticket) = "#{ASK}\n# #{ticket.fetch('id')}: #{ticket.fetch('title')}\n\n#{ticket.fetch('description')}\n"
        def transcript(stage) = File.join(stage.root, "session.jsonl")

        def request(argv, stage:, timeout:)
          env = argv.env.then { |given| given.merge("PATH" => "#{stage.bin}:#{given.fetch('PATH')}") }
          VanillaStream::Request.new(argv: argv.to_a, cwd: stage.repo, env: env, input: argv.input, transcript_path: transcript(stage), timeout: timeout)
        end

        def measure(argv, stage:)
          spec = VanillaTranscript::Spec.new(runner: argv.runner, model: argv.model, allowance: argv.budget_usd, repo_dir: stage.repo)
          VanillaTranscript.parse_file(transcript(stage), spec: spec).metrics.transform_keys(&:to_s).slice("status", "error", "settled_usd", "reserved_usd", "model_calls")
        end

        # Only the last line counts, and only when nothing before the words takes them back.
        def claimed?(stage)
          final = File.readlines(transcript(stage), encoding: Encoding::UTF_8).reverse.find { |line| line.include?('"type":"result"') }
          before, words, = JSON.parse(final.to_s)["result"].to_s.strip.lines.last.to_s.partition(READY)
          !words.empty? && !before.match?(DENIAL)
        rescue JSON::ParserError
          false
        end
      end
    end
  end
end
