# frozen_string_literal: true

require "json"
require_relative "prompts"
require_relative "telemetry"

module GiraffeAbBench
  # Parses JSON verdict from an adversarial review call.
  module ReviewVerdict
    module_function

    def parse(text)
      doc = JSON.parse(extract_json(text.to_s))
      defects = Array(doc["defects"]).map(&:to_s).reject(&:empty?)
      [doc["verdict"].to_s == "revise" && !defects.empty?, defects]
    rescue JSON::ParserError, TypeError
      [false, []]
    end

    def extract_json(text)
      first = text.index("{")
      last = text.rindex("}")
      first && last && last > first ? text[first..last] : text
    end
  end

  # Single-session BUILD with structured self-introspection checklist (shared control arm across both axes).
  class SelfIntrospectionArm
    def initialize(build_client:, timeout: 150)
      @build_client, @timeout = build_client, timeout
    end

    def execute(task:, worktree:)
      telemetry = Telemetry.new
      prompt = Prompts.inline_build(task: task, checklist: true)
      telemetry.record(build_client.run(prompt: prompt, cwd: worktree, writable: true,
                                        limits: {timeout: timeout, max_turns: 18}))
      telemetry
    end

    private

    attr_reader :build_client, :timeout
  end

  # BUILD followed by fresh-context adversarial review and conditional targeted fix pass.
  class AdversarialReviewArm
    def initialize(build_client:, review_client:, worktree_manager:, timeout: 180)
      @build_client, @review_client, @worktree_manager, @timeout = build_client, review_client, worktree_manager, timeout
    end

    def execute(task:, worktree:)
      telemetry = Telemetry.new
      run_build(task: task, worktree: worktree, telemetry: telemetry)
      revise, defects = run_review(task: task, worktree: worktree, telemetry: telemetry)
      run_fix(task: task, worktree: worktree, defects: defects, telemetry: telemetry) if revise
      telemetry
    end

    private

    attr_reader :build_client, :review_client, :worktree_manager, :timeout

    def run_build(task:, worktree:, telemetry:)
      prompt = Prompts.inline_build(task: task, checklist: false)
      telemetry.record(build_client.run(prompt: prompt, cwd: worktree, writable: true,
                                        limits: {timeout: build_budget, max_turns: 16}))
    end

    def run_review(task:, worktree:, telemetry:)
      diff = worktree_manager.diff_text(worktree: worktree)
      return [false, []] if diff.strip.empty?
      metric = telemetry.record(review_client.run(prompt: Prompts.adversarial_review(task: task, diff: diff),
                                                  cwd: worktree, writable: false, limits: {timeout: review_budget, max_turns: 8}))
      ReviewVerdict.parse(metric.text)
    end

    def run_fix(task:, worktree:, defects:, telemetry:)
      prompt = Prompts.targeted_fix(task: task, defects: defects)
      telemetry.record(build_client.run(prompt: prompt, cwd: worktree, writable: true,
                                        limits: {timeout: fix_budget, max_turns: 10}))
    end

    def build_budget = [(timeout * 0.55).round, 45].max
    def review_budget = [(timeout * 0.25).round, 30].max
    def fix_budget = [(timeout * 0.30).round, 30].max
  end

  # Pre-build investigation brief from a cheap/free model handed to primary BUILD.
  class CheapResearchArm
    def initialize(research_client:, build_client:, timeout: 180)
      @research_client, @build_client, @timeout = research_client, build_client, timeout
    end

    def execute(task:, worktree:)
      telemetry = Telemetry.new
      brief = run_research(task: task, worktree: worktree, telemetry: telemetry)
      prompt = brief.empty? ? Prompts.inline_build(task: task, checklist: true) : Prompts.researched_build(task: task, brief: brief)
      telemetry.tap { |log| log.record(build_client.run(prompt: prompt, cwd: worktree, writable: true, limits: {timeout: build_budget, max_turns: 16})) }
    end

    private

    attr_reader :research_client, :build_client, :timeout

    def run_research(task:, worktree:, telemetry:)
      prompt = Prompts.cheap_research(task: task)
      limits = {timeout: research_budget, max_turns: 10}
      telemetry.record(research_client.run(prompt: prompt, cwd: worktree, writable: false, limits: limits)).text
    end

    def research_budget = [(timeout * 0.35).round, 30].max
    def build_budget = [(timeout * 0.65).round, 45].max
  end
end
