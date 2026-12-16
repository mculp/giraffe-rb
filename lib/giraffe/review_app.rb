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
    def initialize(argv, command: Command.new)
      @argv, @command = argv, command
    end

    def deploy_review_app(worktree:, candidate_sha:, pr_number:, idempotency_key:)
      env = environment(action: "deploy", candidate_sha: candidate_sha, pr_number: pr_number, key: idempotency_key)
      result = command.capture(argv, cwd: worktree, clean_env: true, env: env)
      deployment(result).merge("candidate_sha" => candidate_sha)
    end

    # The command is given the approved copy of the script, which is checked against the approved digest here, just
    # before it is run. The worktree's own file is never what executes. The rest of what it is run with (worktree:,
    # candidate_sha:, pr_number: and idempotency_key:) is the same as for a deployment.
    def seed_review_app(deployment:, script_sha256:, script_path:, **run)
      raise Error, "the approved seed script changed before it was run" unless File.file?(script_path) && Digest::SHA256.file(script_path).hexdigest == script_sha256
      env = environment(action: "seed", candidate_sha: run[:candidate_sha], pr_number: run[:pr_number], key: run[:idempotency_key])
      command.run!(argv, cwd: run[:worktree], clean_env: true,
                   env: env.merge("GIRAFFE_SEED_SHA256" => script_sha256, "GIRAFFE_SEED_FILE" => script_path, "GIRAFFE_DEPLOYMENT" => JSON.generate(deployment)))
      {"script_sha256" => script_sha256, "candidate_sha" => run[:candidate_sha], "seeded" => true}
    end

    private

    attr_reader :argv, :command

    def deployment(result)
      return parse(result.fetch("stdout")) if result.fetch("status").zero?

      {"status" => "failed", "reason" => "deploy exited #{result['status']}: #{Command.tail(result.fetch('stderr'))}"}
    end

    def parse(out)
      deployment = JSON.parse(out)
      raise Error, "the review app command must print a JSON object" unless deployment.is_a?(Hash)
      deployment
    rescue JSON::ParserError => e
      raise Error, "the review app command printed invalid JSON: #{e.message}"
    end

    def environment(action:, candidate_sha:, pr_number:, key:)
      ENV.slice(*Command::PROJECT_ENV).merge("GIRAFFE_ACTION" => action, "GIRAFFE_CANDIDATE_SHA" => candidate_sha,
                                             "GIRAFFE_PR_NUMBER" => pr_number.to_s, "GIRAFFE_IDEMPOTENCY_KEY" => key)
    end
  end
end
