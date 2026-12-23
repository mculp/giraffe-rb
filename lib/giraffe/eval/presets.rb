# frozen_string_literal: true

module Giraffe
  module Eval
    # The arms that can be named on the command line. Giraffe presets are config overrides; vanilla presets run a plain
    # single-agent CLI in the same isolated repository with no workflow engine enforcing steps.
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
        "sonnet56-high" => {"model" => "claude-sonnet-5-6[high]"},
        # The lean factory: one model throughout, and no INVESTIGATE step.
        "inline-sonnet56-medium" => {"model" => "claude-sonnet-5-6[medium]", "workflow" => {"removed" => ["INVESTIGATE"]}},
        "inline-sonnet56-high" => {"model" => "claude-sonnet-5-6[high]", "workflow" => {"removed" => ["INVESTIGATE"]}}
      }.freeze

      VANILLA = {
        "vanilla-sonnet56-medium" => {"mode" => "vanilla", "runner" => "claude", "model" => "claude-sonnet-5-6", "effort" => "medium"},
        "vanilla-sonnet56-high" => {"mode" => "vanilla", "runner" => "claude", "model" => "claude-sonnet-5-6", "effort" => "high"},
        "vanilla-opus56-max" => {"mode" => "vanilla", "runner" => "claude", "model" => "claude-opus-5-6", "effort" => "max"},
        "vanilla-codex-astra" => {"mode" => "vanilla", "runner" => "codex", "model" => "gpt-6.3-astra", "effort" => "high"}
      }.freeze

      NAMED = ALL.merge(VANILLA).freeze
    end
  end
end
