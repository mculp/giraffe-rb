# frozen_string_literal: true

require_relative "../../errors"

module Giraffe
  module Steps
    class ReviewApp < PostPublication
      # What the deployment and the scenarios run on it say together: whether a person could use the review app.
      class DeploymentReport
        attr_reader :deployment, :scenarios

        # The report of a deployment nothing has been run on yet, with the scenarios its command chose to run itself.
        def self.of(deployment) = new(deployment, scenarios: deployment.fetch("scenarios", []))

        def initialize(deployment, scenarios:)
          @deployment, @scenarios = deployment, scenarios
          raise Error, "review app scenarios require a name and a passed or failed status" unless valid?
        end

        def with(more) = self.class.new(deployment, scenarios: scenarios + more)

        def failure_reason
          return deployment_failure if deployment["status"] == "failed"
          failed = scenarios.select { |row| row["status"] == "failed" }
          failed.map { |row| [row["name"], row["reason"]].compact.join(": ") }.join("; ") if failed.any?
        end

        private

        def deployment_failure
          reason = deployment["reason"]
          reason || "deployment reported failure"
        end

        def valid?
          scenarios.is_a?(Array) && scenarios.all? { |row| row.is_a?(Hash) && row["name"].is_a?(String) && %w[passed failed].include?(row["status"]) }
        end
      end
      private_constant :DeploymentReport
    end
  end
end
