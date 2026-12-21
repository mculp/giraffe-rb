# frozen_string_literal: true

module PrGraph
  # The CLI resolves aliases. Use the first-party defaults only when the bill omits the concrete ID.
  class ClaudeModel
    DEFAULTS = {"opus" => "opus-5-6", "sonnet" => "sonnet-5-6", "haiku" => "haiku-5-5", "fable" => "fable-5-2"}.freeze
    ID = /\A(opus|sonnet|haiku|fable|mythos)(?:-(\d+)(?:[-.](\d+))?)?\z/

    def initialize(name)
      id = normalize(name)
      @tier, major, minor = DEFAULTS.fetch(id, id).match(ID)&.captures
      @major, @minor = major.to_i, minor.to_i
    end

    attr_reader :tier

    # Unknown provider IDs pass through to the CLI. Known models must support the requested level.
    def supports_effort?(level)
      return true unless tier
      return major >= 5 if tier == "haiku"
      return true if major >= 5 || (major == 4 && minor >= 7)
      major == 4 && minor == 6 && level != "xhigh"
    end

    def cost(tokens, requests:)
      rates = pricing(tokens, requests: requests)
      return unless rates
      input, output, read = rates
      writes = tokens[:cache_w5] * 1.25 + tokens[:cache_w1] * 2
      ((tokens[:input] + writes) * input + tokens[:cache_read] * read + tokens[:output] * output) / 1_000_000.0
    end

    private

    attr_reader :major, :minor

    def normalize(name)
      bare = name.to_s.downcase.sub(/\A(?:[a-z]+\.)?anthropic\./, "").sub(/\[(?:1m|200k)\]\z/, "")
      bare = bare.sub(/-v\d+:\d+\z/, "").sub(/[-@](?:\d{8}|latest)\z/, "")
      bare.delete_prefix("claude-").sub(/\A(3(?:[-.]\d+)?)-(haiku|sonnet|opus)\z/, '\2-\1')
    end

    # Standard USD per million input, output and cache-read tokens, respectively.
    # https://platform.claude.com/docs/en/about-claude/pricing
    def pricing(tokens, requests:)
      return opus if tier == "opus"
      return sonnet if tier == "sonnet"
      return haiku_prompt_rate(tokens, requests: requests) if tier == "haiku" && major == 5
      return haiku if tier == "haiku"
      premium if %w[fable mythos].include?(tier)
    end

    def opus
      return [4, 20, 0.2] if major == 5 && minor >= 5
      return [5, 25, 0.5] if major == 5 || (major == 4 && minor >= 5)
      [15, 75, 1.5] if [3, 4].include?(major)
    end

    def sonnet
      return [2, 10, 0.1] if major == 5 && minor >= 5
      return [2, 10, 0.2] if major == 5
      [3, 15, 0.3] if [3, 4].include?(major)
    end

    def haiku
      return [1, 5, 0.1] if major == 4
      return [0.8, 4, 0.08] if major == 3 && minor == 5
      [0.25, 1.25, 0.025] if major == 3
    end

    # The cutoff applies to a single prompt. A larger aggregate might consist entirely of short prompts.
    def haiku_prompt_rate(tokens, requests:)
      prompt = tokens.values_at(:input, :cache_w5, :cache_w1, :cache_read).sum
      return [0.1, 0.5, 0.01] if prompt <= 100_000
      [0.5, 2.5, 0.05] if requests == 1
    end

    def premium
      return [8, 40, 0.2] if major == 5 && minor >= 2
      [10, 50, 1] if major == 5 || tier == "mythos"
    end
  end
end
