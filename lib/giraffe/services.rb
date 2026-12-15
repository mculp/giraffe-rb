# frozen_string_literal: true

require_relative "../../scripts/outcome_contract"
require_relative "../../scripts/ac_audit_contract"
require_relative "../../scripts/spec_audit_contract"

module Giraffe
  # What a harness lends its steps. A StepContext is made for one attempt, but this lives as long as the harness.
  class Services
    attr_reader :git, :checks, :github, :model, :feedback, :review_app

    # feedback answers automated review feedback (PrGraph::GitHubFeedback); review_app deploys and seeds a candidate
    # and is nil where the repository names no way to (see Workflows::Conditions).
    def initialize(git:, checks:, model:, **adapters)
      @git, @checks, @model = git, checks, model
      @github, @feedback, @review_app = adapters.fetch(:github), adapters[:feedback], adapters[:review_app]
    end

    # Each reads its reference file when made, so each waits until a step wants it, and is then kept.
    def outcome_contract = @outcome_contract ||= PrGraph::OutcomeContract.new
    def ac_audit_contract = @ac_audit_contract ||= PrGraph::AcAuditContract.new
    def spec_audit_contract = @spec_audit_contract ||= PrGraph::SpecAuditContract.new
  end
end
