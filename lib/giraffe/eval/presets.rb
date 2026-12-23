# frozen_string_literal: true

module Giraffe
  module Eval
    # The arms that can be named on the command line. Each is a set of Giraffe config overrides, so an arm is
    # exactly what a run of that configuration does.
    module Presets
      ADVERSARIAL_PROMPT = "Review this candidate as an adversary who did not write it. Assume it is wrong until the " \
                           "diff and the code prove otherwise: look for unmet requirements, unhandled edge cases, broken " \
                           "callers and tests that would pass without the fix. Report as blocking only defects you can point to."
      ADVERSARIAL_NODE = {"id" => "w-adversarial", "kind" => "review", "name" => "Adversarial review",
                          "before" => "VERIFY", "after" => [], "prompt" => ADVERSARIAL_PROMPT}.freeze

      ALL = {
        # The engine's default: BUILD asks for its own review of the candidate.
        "self-review" => {},
        "adversarial-review" => {"workflow" => {"nodes" => [ADVERSARIAL_NODE]}},
        "cheap-research" => {"models" => {"investigate" => "haiku"}},
        # No INVESTIGATE step: PLAN researches the repository itself.
        "inline-research" => {"workflow" => {"removed" => ["INVESTIGATE"]}},
        "sonnet56-medium" => {"model" => "claude-sonnet-5-6[medium]"},
        "sonnet56-high" => {"model" => "claude-sonnet-5-6[high]"}
      }.freeze
    end
  end
end
