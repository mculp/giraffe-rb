# frozen_string_literal: true

require "digest"
require_relative "post_publication"
require_relative "../safe_path"

module Giraffe
  module Steps
    # Puts the candidate on a review app, for a ticket that changes what people see. A seed script, if the repository
    # names one, runs only after a person has approved its exact bytes, shown with their SHA-256. The candidate is
    # deployed and seeded once, however often this step is run.
    class ReviewApp < PostPublication
      private

      Seed = Data.define(:bytes, :sha256)
      private_constant :Seed

      def wake_kind = "review_app"

      def perform
        prerequisite_met?
        content = record_review(context.wake_id("review_app"))
        return context.finish if content.fetch("status") == "passed"
        fail_red("The review app is not usable: #{content['reason']}", cause: [content["reason"]])
      end

      def record_review(wake)
        context.attempted_artifact("browser_review") || store_review(wake)
      end

      def store_review(wake)
        content = review
        # The artifact contract takes a wake source only once it has fired, so the wake fires before the result is put.
        context.fire_wake(wake, kind: "review_app")
        context.put("browser_review", content: content, candidate: candidate, perspective: "external_service", wake_id: wake, covered: context.clause_ids)
        content
      end

      def review
        seed = approved_seed
        deployment = deploy
        review_deployment(deployment, seed: seed)
      end

      def approved_seed
        sha = context.runtime.dig("approved_review_app_seeds", candidate)
        return sha if sha
        seed = seed_script
        remember_approved_seed(seed) if seed
      end

      def remember_approved_seed(seed)
        approve!(seed)
        store_approved_copy(seed)
        context.run.checkpoint_entry("approved_review_app_seeds", key: candidate, value: seed.sha256)
        seed.sha256
      end

      def store_approved_copy(seed)
        path = approved_copy(seed.sha256)
        return if File.file?(path) && Digest::SHA256.file(path).hexdigest == seed.sha256
        File.unlink(path) if File.exist?(path)
        File.binwrite(path, seed.bytes, perm: 0o400)
      end

      def review_deployment(deployment, seed:)
        scenarios = scenarios_from(deployment)
        reason = failure_reason(deployment, scenarios: scenarios)
        seeded = seed_app(seed, deployment: deployment) if seed && !reason
        review_result(deployment, scenarios: scenarios, seed: seeded, reason: reason)
      end

      def review_result(deployment, scenarios:, seed:, reason:)
        common_fields(reason ? "failed" : "passed").merge("deployment" => deployment, "seed_manifest" => seed, "scenarios" => scenarios, "reason" => reason)
      end

      def scenarios_from(deployment)
        scenarios = deployment.fetch("scenarios", [])
        valid = scenarios.is_a?(Array) && scenarios.all? { |row| row.is_a?(Hash) && row["name"].is_a?(String) && %w[passed failed].include?(row["status"]) }
        raise Error, "review app scenarios require a name and a passed or failed status" unless valid
        scenarios
      end

      def failure_reason(deployment, scenarios:)
        return deployment_failure(deployment) if deployment["status"] == "failed"
        failed = scenarios.select { |row| row["status"] == "failed" }
        return if failed.empty?
        failed.map { |row| [row["name"], row["reason"]].compact.join(": ") }.join("; ")
      end

      def deployment_failure(deployment)
        reason = deployment["reason"]
        reason || "deployment reported failure"
      end

      def deploy
        key = effect_key("deploy", candidate)
        once(key, intent: {"effect" => "deploy"}) do
          context.review_app.deploy_review_app(worktree: worktree, candidate_sha: candidate, pr_number: pr_number, idempotency_key: key)
        end
      end

      def seed_app(sha, deployment:)
        key = effect_key("seed", candidate, sha)
        once(key, intent: {"effect" => "seed", "script_sha256" => sha}) do
          context.review_app.seed_review_app(**seed_arguments(sha, deployment: deployment), idempotency_key: key)
        end
      end

      def seed_arguments(sha, deployment:)
        {worktree: worktree, deployment: deployment, candidate_sha: candidate, pr_number: pr_number,
         script_sha256: sha, script_path: approved_copy(sha)}
      end

      def seed_script
        path = context.run.config["review_app_seed"]
        return unless path
        bytes = File.binread(SafePath.new(worktree).file(path))
        Seed.new(bytes: bytes, sha256: Digest::SHA256.hexdigest(bytes))
      end

      # The exact approved bytes, kept in the run's directory. This copy, not the worktree's file, is what the seed runs.
      def approved_copy(sha) = File.join(context.run.directory, "seed-#{sha}")

      def ask_approval(id, seed:)
        context.ask_a_person(id, text: "Approve running this seed script (SHA-256 #{seed.sha256}) on the review app for #{candidate}? Reply yes to approve.\n\n" \
                                 "#{seed.bytes.dup.force_encoding('UTF-8').scrub}")
      end

      # An answer to this question, for this candidate and these bytes, and no other, lets the seed run.
      def approve!(seed)
        id = "seed-approve-#{candidate}-#{seed.sha256}"
        answer = context.run.state.dig("answers", id, "answer") || ask_approval(id, seed: seed)
        raise Error, "the seed script (SHA-256 #{seed.sha256}) was not approved" unless answer.strip.casecmp?("yes")
      end
    end
  end
end
