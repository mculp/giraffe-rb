# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      module Gh
        # GitHub, or gh, says no.
        class Refused < StandardError; end
        # Real gh can do this and the simulation cannot. The scorecard counts these, because a trial that needed one was
        # not a fair trial.
        class Unsupported < StandardError; end
      end
    end
  end
end
