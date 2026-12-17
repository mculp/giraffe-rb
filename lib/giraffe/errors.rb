# frozen_string_literal: true

module Giraffe
  class Error < StandardError
    # What a failed model call reported spending, when it got as far as reporting.
    attr_accessor :usage
  end
  # Marker shared by errors that refuse a model output so resuming asks the model again.
  module RefusableOutput; end

  # A model output the harness will not use. Resuming asks again rather than replaying it.
  class InvalidOutput < Error
    include RefusableOutput
  end

  class PatchRejected < Error
    include RefusableOutput
  end

  class UnstorableContent < Error
    include RefusableOutput
  end
  # A command that ran past its time or output limit.
  class CommandLimit < Error; end
  # A spec that fails with no mutation applied, which is the candidate's fault rather than the auditor's.
  class BaselineFailed < Error; end
  # A model call that stopped because it used its whole turn budget.
  class MaxTurns < Error; end
  # A run that reached an un-resettable safety ceiling (wall-clock time, model calls, BUILD attempts, or loop ticks).
  class RunLimitExceeded < Error; end
  class Parked < Error; end
  class Cancelled < Error; end
  class RunLocked < Error; end
end
