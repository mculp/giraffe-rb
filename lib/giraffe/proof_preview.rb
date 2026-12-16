# frozen_string_literal: true

require_relative "run"
require_relative "services"
require_relative "step_context"
require_relative "steps/desc_sync"

module Giraffe
  # Shows the proof section Desc Sync would write for a run's current candidate. Read-only: it reads the run's evidence,
  # makes no outside call and records nothing.
  module ProofPreview
    NODE = "DESC-SYNC"

    def self.call(run)
      services = Services.new(git: nil, checks: nil, model: nil, github: nil)
      context = StepContext.new(run: run, services: services, node: NODE, attempt: nil)
      {"node" => NODE, "path" => run.path, "proof" => Steps::DescSync.new.preview(context)}
    end
  end
end
