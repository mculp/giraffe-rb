# frozen_string_literal: true

require "digest"
require "json"
require_relative "../workflows/progress"
require_relative "mirror_calls"
require_relative "mirror_tool_outputs"

module Giraffe
  # Coordinates mirroring of tool_outputs/*.json and run.calls.jsonl alongside checkpoint SHA updates.
  class MirrorExtras
    def self.canonical(value)
      return value.sort.to_h { |key, item| [key, canonical(item)] } if value.is_a?(Hash)
      value.is_a?(Array) ? value.map { |item| canonical(item) } : value
    end

    def self.canonical_digest(value) = Digest::SHA256.hexdigest(JSON.generate(canonical(value)))

    def self.apply_output_shas(before, scrubbed:, graph:, updated_shas:)
      progress = scrubbed.dig("runtime", "workflow_progress")
      return progress if updated_shas.empty? || !progress.is_a?(Hash)
      replaced = progress.transform_values { |record| update_record_sha(record, updated_shas: updated_shas) }
      refresh_subjects(replaced, before: before, after: scrubbed, graph: graph)
    end

    def self.update_record_sha(record, updated_shas:)
      return record unless record.is_a?(Hash)
      updated = updated_shas.key?(record["outputs_ref"]) ? record.merge("outputs_sha256" => updated_shas.fetch(record["outputs_ref"])) : record
      updated["history"].is_a?(Array) ? updated.merge("history" => updated["history"].map { |e| update_record_sha(e, updated_shas: updated_shas) }) : updated
    end

    def self.refresh_subjects(replaced, before:, after:, graph:)
      nodes = ordered_nodes(before.dig("config", "workflow_snapshot"))
      return replaced if nodes.empty? || graph.nil?
      context = {old_prog: Workflows::Progress.new(state: before, graph: graph), state: after, graph: graph}
      nodes.reduce(replaced) { |acc, node| refresh_node(acc, node: node, context: context) }
    end

    # Every added node, in the order they run, because what one recorded is part of the subject of those that wait for it.
    def self.ordered_nodes(workflow)
      return [] unless workflow.is_a?(Hash)
      added = Array(workflow["nodes"]).to_h { |node| [node["id"], node] }
      Array(workflow["steps"]).filter_map { |id| added[id] }
    end

    def self.refresh_node(progress, node:, context:)
      record = progress[node["id"]]
      return progress unless record.is_a?(Hash) && record["subject"] == context[:old_prog].subject(node)
      next_state = context[:state].merge("runtime" => context[:state].fetch("runtime").merge("workflow_progress" => progress))
      next_subject = Workflows::Progress.new(state: next_state, graph: context[:graph]).subject(node)
      next_subject == record["subject"] ? progress : progress.merge(node["id"] => record.merge("subject" => next_subject))
    end

    def initialize(store, mirror:)
      @store = store
      @mirror = mirror
    end

    def publish(state)
      digests, updated_shas = MirrorToolOutputs.new(store, mirror: mirror).publish(state)
      calls_meta = MirrorCalls.new(store, mirror: mirror).publish
      [{"tool_outputs" => digests.empty? ? nil : digests, "calls" => calls_meta}.compact, updated_shas]
    end

    private

    attr_reader :store, :mirror
  end
end
