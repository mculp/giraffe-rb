# frozen_string_literal: true

require_relative "contract"
require_relative "validation"

module Giraffe
  module Workflows
    # The node types an operator may choose from, and the one validator that says
    # why an insertion is unavailable. Every editing surface (panel, CLI, natural
    # language) asks this module, so a refusal is identical on each of them.
    #
    # A +run+ is a plain hash:
    #   "status"    - the run status
    #   "snapshot"  - the workflow snapshot in force
    #   "revision"  - the workflow revision id in force (default 1)
    #   "attempts"  - the coordinator graph's attempts (id => {"node","state"})
    #   "events"    - the run's events (a publish event means too late)
    module Catalog
      PUBLISH = "PUBLISH"
      DEFAULT_TYPE = "approval"
      BLOCKED_STATUSES = %w[draft_pr delivered cancelled unconfirmed failed completed complete done error].freeze
      STALE = "This workflow changed since you looked at it. Reload and try again."
      SAY = "Say, for example, “Add a Human Approval gate before Publish.”"

      PHRASE = /\A(?:please\s+)?(?:add|insert|put)\s+(?:(?:an?|the)\s+)?(?<type>[a-z ]+?)\s*(?:gate|node|step)?\s+before\s+(?<stage>[a-z]+)\s*[.!]?\z/i

      def catalog(run = nil, before: PUBLISH)
        NodeTypes.all.map { |type| entry(type, run: run, before: before) }
      end

      def entry(type, run:, before:)
        reason = run ? refusal(run, kind: type.kind, before: before) : nil
        {"kind" => type.kind, "label" => type.label, "requires" => type.fields,
         "can" => type.can, "executable" => type.live?, "allowed_before" => type.placement,
         "available" => run ? reason.nil? : type.live?, "reason" => reason}
      end

      # The one validator. Returns a plain-language reason, or nil when allowed.
      def refusal(run, kind:, before: PUBLISH, expected_revision: nil)
        return "Choose a known node type." unless NodeTypes.known?(kind)
        return "Choose a step to insert before." unless Contract::STAGES.include?(before)
        reason = state_reason(run) || stale(run, expected: expected_revision) || stage_reason(run, before: before)
        reason || type_reason(NodeTypes.fetch(kind), snapshot: run["snapshot"], before: before)
      end

      def validate!(run, kind:, before: PUBLISH, expected_revision: nil)
        reason = refusal(run, kind: kind, before: before, expected_revision: expected_revision)
        return true unless reason
        raise Conflict, reason if reason == STALE
        raise Invalid, reason
      end

      def state_reason(run)
        return "This run has no pinned workflow to edit." unless run["snapshot"].is_a?(Hash)
        "The run is #{run['status']}, so its workflow can no longer change." if BLOCKED_STATUSES.include?(run["status"])
      end

      def stale(run, expected:)
        STALE unless expected.nil? || expected == revision(run)
      end

      def revision(run) = run.fetch("revision", 1) || 1

      def stage_reason(run, before:)
        return "The workflow ends before #{label(before)}, so there is nothing to put a gate in front of." unless Array(run["snapshot"]["steps"]).include?(before)
        return "#{label(before)} is skipped by this workflow, so a gate cannot be placed before it." if skipped?(run, before: before)
        return "#{label(before)} has already started or finished, so it is too late to add a gate." if started?(run, before: before)
        "#{label(before)} has already published, so it is too late to add a gate." if published?(run)
      end

      def skipped?(run, before:) = Array(run["snapshot"]["skips"]).any? { |entry| entry.is_a?(Hash) && entry["node"] == before }

      def started?(run, before:)
        Contract::STAGES.drop(Contract::STAGES.index(before)).any? { |stage| attempted?(run, stage: stage) }
      end

      def published?(run) = Array(run["events"]).any? { |event| event["e"] == "publish" }
      def attempted?(run, stage:) = run.fetch("attempts", {}).to_h.values.any? { |attempt| attempt["node"] == stage }

      def type_reason(type, snapshot:, before:)
        return "#{type.label} cannot be placed before #{label(before)}." unless type.placement.include?(before)
        return "#{type.label} cannot be added to a running workflow yet; add it to a template before starting." unless type.live?
        return "A live gate can only be added on the connection leading to Publish." unless before == PUBLISH
        "A #{type.label} gate already sits before #{label(before)}." if duplicate?(snapshot, kind: type.kind, before: before)
      end

      def duplicate?(snapshot, kind:, before:)
        Array(snapshot["nodes"]).any? { |node| node["kind"] == kind && node["before"] == before }
      end

      def label(stage) = NodeTypes.stage(stage).label

      def kind_named(words) = NodeTypes.all.find { |type| [type.label.downcase, type.kind].include?(words) }&.kind

      # Deterministic natural-language route; yields the same payload schema.
      def parse(text)
        match = PHRASE.match(text.to_s.strip) or raise Invalid, SAY
        kind = kind_named(match[:type].downcase.squeeze(" ").strip) or raise Invalid, "Choose a known node type."
        stage = match[:stage].upcase
        raise Invalid, "Choose a step to insert before." unless Contract::STAGES.include?(stage)
        {"node_type" => kind, "before" => stage}
      end
    end
  end
end
