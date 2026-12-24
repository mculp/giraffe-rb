# frozen_string_literal: true

require "digest"
require "json"
require_relative "../../scripts/event_log"
require_relative "store/schema"

module PrGraph
  # The JSON Schemas (draft 2020-12) Temper enforces on each data artifact kind a run is stored under,
  # built from the v1 contracts at runtime so the store refuses what the logs would refuse. Each schema's
  # title carries a digest of the schema, so a store can tell whether Temper holds the current one.
  #
  # One kind per log (`giraffe-run-event-log`, `-artifact-log`, `-failure-log`), one for coordinator
  # manifests, and one per artifact family (`giraffe-run-<family>`, with `_` as `-`). The `giraffe-run-`
  # prefix keeps them apart from the kinds the finished-run record commits (`scripts/run_record.rb`).
  module Shapes
    ROOT = File.expand_path("../..", __dir__)
    EVENT_LOG = "giraffe-run-event-log"
    ARTIFACT_LOG = "giraffe-run-artifact-log"
    FAILURE_LOG = "giraffe-run-failure-log"
    MANIFEST = "giraffe-run-manifest"
    TOOL_OUTPUT = "giraffe-run-tool-output"
    CALL_LOG = "giraffe-run-call-log"
    HARNESS = "giraffe-harness-state"
    # A live run's current status for remote readers, beside the full-state checkpoints under HARNESS.
    HARNESS_LIVE = "giraffe-harness-live"
    HARNESS_LIVE_FIELDS = %w[version run_id revision status questions error].freeze
    DIALECT = "https://json-schema.org/draft/2020-12/schema"
    # JSON Schema keeps these as patterns. They stay inside the dialect Temper and Ruby share: no \d, no
    # inline flags, and a case-insensitive class spelled out.
    PATTERNS = {
      "uuid" => "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$",
      "session" => "^[A-Za-z0-9_-]{1,128}$",
      "added_node" => "^w-[a-z0-9-]{1,48}$",
      "git_sha" => "^[0-9a-fA-F]{40}([0-9a-fA-F]{24})?$",
      "sha256" => "^[0-9a-fA-F]{64}$",
      "artifact_ref" => "^[A-Za-z0-9_.-]+\\.artifacts/[0-9a-fA-F-]{36}\\.blob$",
      "tool_output_name" => "^[A-Za-z0-9][A-Za-z0-9._-]{0,127}\\.json$",
      "outcome_id" => "^[A-Za-z0-9][A-Za-z0-9._:/-]{0,127}$",
      "utc_timestamp" => "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?Z$"
    }.freeze

    HIERARCHY_PROPERTIES = {"kind" => {"type" => "string", "enum" => %w[project milestone issue]}, "parent_run_id" => {"type" => %w[string null], "pattern" => PATTERNS.fetch("uuid")}, "children" => {"type" => "object"}, "child_launches" => {"type" => "object"}, "child_launch_errors" => {"type" => "object"}, "project_snapshot" => {"type" => "object"}}.freeze

    module_function

    # The kind an artifact family's evidence is stored under.
    def family_kind(family)
      "giraffe-run-#{family.tr('_', '-')}"
    end

    def family_kinds
      contract("artifact").fetch("families").keys.map { |family| family_kind(family) }
    end

    # Each option turned off gives the shapes runs were pinned to before it existed.
    def build(activity: true, extras: true, added_nodes: true)
      execution = contract("execution")
      execution["events"] = execution.fetch("events").except(*EventLog::ACTIVITY_EVENTS) unless activity
      StoreShapes.new(execution, artifact: contract("artifact"), failure: contract("failure"), options: {extras: extras, added_nodes: added_nodes}).build
    end

    def contract(name)
      JSON.parse(File.read(File.join(ROOT, "references", "#{name}-contract-v1.json")))
    end

    def transition(branches) = StoreSchema.transition(branches)

    def object(properties, *optional)
      StoreSchema.object(properties, optional: optional.fetch(0, {}))
    end

    def branch(*parts, extra: {})
      StoreSchema.branch(StoreSchema::Branch.new(*parts, extra))
    end

    def rule(*args)
      rules, lookup = args
      StoreSchema.rule(rules, lookup: lookup)
    end

    def format(*args)
      name, lookup = args
      StoreSchema.format(name, lookup: lookup)
    end
  end
end
