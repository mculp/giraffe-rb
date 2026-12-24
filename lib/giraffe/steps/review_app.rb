# frozen_string_literal: true

require "digest"
require_relative "post_publication"
require_relative "../safe_path"

module Giraffe
  module Steps
    # Puts the candidate on a review app, for a ticket that changes what people see. A seed script, if the repository
    # names one, runs only after a person has approved its exact bytes, shown with their SHA-256. The candidate is
    # deployed and seeded once, however often this step is run. The browser scenarios PLAN wrote then run on it, and
    # every one must report a result.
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
        report = DeploymentReport.new(deployment)
        return review_result(report, seed: nil) if report.failure_reason
        review_usable(report, seed: seed)
      end

      # The planned scenarios run after the seed, because they may need the records it makes.
      def review_usable(report, seed:)
        seeded = seed_app(seed, deployment: report.deployment) if seed
        review_result(report.with(planned_results(report.deployment)), seed: seeded)
      end

      def review_result(report, seed:)
        reason = report.failure_reason
        common_fields(reason ? "failed" : "passed").merge("deployment" => report.deployment, "seed_manifest" => seed, "scenarios" => report.scenarios, "reason" => reason)
      end

      # The plan's own scenarios, run once for each candidate and set of scenarios. A plan without any runs none.
      def planned_results(deployment)
        planned = PlannedScenarios.from(context)
        return [] if planned.empty?
        key = effect_key("scenarios", candidate, planned.sha256)
        once(key, intent: {"effect" => "scenarios"}) { planned.run(deployment, candidate: candidate, pr_number: pr_number, key: key) }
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

require_relative "review_app/deployment_report"
require_relative "review_app/planned_scenarios"
