# frozen_string_literal: true

require_relative "../../errors"

module Giraffe
  module Steps
    class ReviewApp < PostPublication
      # What the deployment and the scenarios run on it say together: whether a person could use the review app.
      class DeploymentReport
        attr_reader :deployment, :scenarios

        def initialize(deployment, scenarios: deployment.fetch("scenarios", []))
          @deployment, @scenarios = deployment, scenarios
          raise Error, "review app scenarios require a name and a passed or failed status" unless valid?
        end

        def with(more) = self.class.new(deployment, scenarios: scenarios + more)

        def failure_reason
          return deployment["reason"] || "deployment reported failure" if deployment["status"] == "failed"
          failed = scenarios.select { |row| row["status"] == "failed" }
          failed.map { |row| [row["name"], row["reason"]].compact.join(": ") }.join("; ") if failed.any?
        end

        private

        def valid?
          scenarios.is_a?(Array) && scenarios.all? { |row| row.is_a?(Hash) && row["name"].is_a?(String) && %w[passed failed].include?(row["status"]) }
        end
      end
      private_constant :DeploymentReport
    end
  end
end
