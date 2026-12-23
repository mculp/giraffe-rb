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

      SONNET_MEDIUM = {"model" => "claude-sonnet-5-6[medium]"}.freeze
      SONNET_HIGH = {"model" => "claude-sonnet-5-6[high]"}.freeze
      # INVESTIGATE's three calls, which a workflow has to ask for.
      DEEP = {"workflow" => {"settings" => {"INVESTIGATE" => {"enabled" => true}}}}.freeze
      # What the default already does, kept for the arms that named it first: the stage is removed, not skipped.
      INLINE = {"workflow" => {"removed" => ["INVESTIGATE"]}}.freeze

      ALL = {
        # The engine's default: PLAN researches the repository, and BUILD asks for its own review of the candidate.
        "self-review" => {},
        "adversarial-review" => {"workflow" => {"nodes" => [ADVERSARIAL_NODE]}},
        # Naming a model for INVESTIGATE runs it.
        "cheap-research" => {"models" => {"investigate" => "haiku"}},
        "deep-investigate" => DEEP,
        "deep-investigate-sonnet56-medium" => SONNET_MEDIUM.merge(DEEP),
        "sonnet56-medium" => SONNET_MEDIUM,
        "sonnet56-high" => SONNET_HIGH,
        "inline-research" => INLINE,
        "inline-sonnet56-medium" => SONNET_MEDIUM.merge(INLINE),
        "inline-sonnet56-high" => SONNET_HIGH.merge(INLINE)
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
