# frozen_string_literal: true

require "digest"
require "json"
require_relative "errors"
require_relative "command"

module Giraffe
  # The repository's own way to put a candidate on a review app, named by its review_app_command. It is run with the
  # candidate, the pull request and an idempotency key in its environment, and prints a JSON object naming the
  # deployment. The same key asks for the same deployment, so a command that is run again after an interruption can
  # return the one that exists.
  class ReviewApp
    Target = Data.define(:worktree, :candidate_sha, :pr_number, :idempotency_key)

    def initialize(argv, command: Command.new)
      @argv, @command = argv, command
    end

    def deploy_review_app(**run)
      target = Target.new(**run)
      result = command.capture(argv, cwd: target.worktree, clean_env: true, env: environment(action: "deploy", target: target))
      deployment(result).merge("candidate_sha" => target.candidate_sha)
    end

    # The command is given the approved copy of the script, which is checked against the approved digest here, just
    # before it is run. The worktree's own file is never what executes. The rest of what it is run with (worktree:,
    # candidate_sha:, pr_number: and idempotency_key:) is the same as for a deployment.
    def seed_review_app(deployment:, script_sha256:, script_path:, **run)
      target = Target.new(**run)
      raise Error, "the approved seed script changed before it was run" unless File.file?(script_path) && Digest::SHA256.file(script_path).hexdigest == script_sha256
      env = environment(action: "seed", target: target).merge("GIRAFFE_SEED_SHA256" => script_sha256, "GIRAFFE_SEED_FILE" => script_path, "GIRAFFE_DEPLOYMENT" => JSON.generate(deployment))
      command.run!(argv, cwd: target.worktree, clean_env: true, env: env)
      {"script_sha256" => script_sha256, "candidate_sha" => target.candidate_sha, "seeded" => true}
    end

    # Runs the plan's browser scenarios on the deployment, after any seed. The command prints a JSON object whose
    # scenarios give each planned id a status. A nonzero exit means they could not be run, which no code change fixes.
    def run_scenarios(deployment:, scenarios:, **run)
      target = Target.new(**run)
      env = environment(action: "scenarios", target: target).merge("GIRAFFE_SCENARIOS" => JSON.generate(scenarios), "GIRAFFE_DEPLOYMENT" => JSON.generate(deployment))
      parse(command.run!(argv, cwd: target.worktree, clean_env: true, env: env))
    end

    private

    attr_reader :argv, :command

    def deployment(result)
      return parse(result.fetch("stdout")) if result.fetch("status").zero?

      {"status" => "failed", "reason" => "deploy exited #{result['status']}: #{Command.tail(result.fetch('stderr'))}"}
    end

    def parse(out)
      result = JSON.parse(out)
      raise Error, "the review app command must print a JSON object" unless result.is_a?(Hash)
      result
    rescue JSON::ParserError => e
      raise Error, "the review app command printed invalid JSON: #{e.message}"
    end

    def environment(action:, target:)
      ENV.slice(*Command::PROJECT_ENV).merge("GIRAFFE_ACTION" => action, "GIRAFFE_CANDIDATE_SHA" => target.candidate_sha,
                                             "GIRAFFE_PR_NUMBER" => target.pr_number.to_s, "GIRAFFE_IDEMPOTENCY_KEY" => target.idempotency_key)
    end
  end
end
