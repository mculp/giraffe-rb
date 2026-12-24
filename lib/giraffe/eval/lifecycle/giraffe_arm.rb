# frozen_string_literal: true

require_relative "../engine"
require_relative "../run_metrics"
require_relative "giraffe_settings"

module Giraffe
  module Eval
    module Lifecycle
      # Giraffe, started as a person starts it, with a workflow that goes on until the pull request is ready.
      class GiraffeArm
        NOT_STARTED = "not_started"

        # +extra+ is what this machine or a rehearsal needs on top of the bench's own settings.
        def initialize(arm, extra: {}, engine: Engine.new)
          @arm, @extra, @engine = arm, extra, engine
        end

        # What the run says of itself. It claims a ready pull request by ending as delivered.
        def call(scenario, stage:, limits:)
          settings = limits.apply(GiraffeSettings.new(stage).to_h).merge(extra)
          stopped = engine.start(arm.settings(settings), ticket: scenario.ticket, directory: stage.root, env: stage.env)
          report = measure(stage) || unstarted(stopped, limits: limits)
          report = report.merge("status" => stopped, "error" => nil) if stopped == "timeout"
          report.merge("claimed" => report["status"] == "delivered")
        end

        # The run's journals, which hold every step, call and reason.
        def evidence(stage) = Dir[File.join(stage.runs_dir, "*", "run*.jsonl")]

        private

        attr_reader :arm, :extra, :engine

        def measure(stage)
          RunMetrics.find(stage.runs_dir)&.to_h&.transform_keys(&:to_s)&.slice("status", "error", "settled_usd", "reserved_usd", "model_calls")
        end

        # A run without a journal, and what Giraffe said when it ended. Its spend is unknown, so the whole allowance counts.
        def unstarted(message, limits:)
          {"status" => NOT_STARTED, "error" => message, "settled_usd" => 0.0, "reserved_usd" => limits.budget, "model_calls" => 0}
        end
      end
    end
  end
end
