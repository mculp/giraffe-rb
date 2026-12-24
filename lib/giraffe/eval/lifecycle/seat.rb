# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      # One trial's place in the bench: which ticket, which side of the comparison, and which time round.
      Seat = Data.define(:scenario, :side, :label, :arm, :round) do
        def name = [scenario.id, side, round].join("-")
        def row = {"scenario" => scenario.id, "side" => side, "arm" => label, "round" => round}
      end
    end
  end
end
