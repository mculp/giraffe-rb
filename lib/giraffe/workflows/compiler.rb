# frozen_string_literal: true

require_relative "validation"
require_relative "graph"
require_relative "merge_rules"
require_relative "inherited_graph"
require_relative "inline_research"
require_relative "origins"
require_relative "project_presets"

module Giraffe
  module Workflows
    # Template inheritance is additive. A project may stop earlier, and
    # instructions accumulate. A derived template cannot remove an ancestor's
    # check, widen its budget, or swap a model an ancestor explicitly pinned.
    class Compiler
      BASE = {"id" => "default", "name" => "Giraffe", "scope" => "repository", "parent" => "default",
              "version" => 1, "finish" => "DONE", "settings" => {}, "nodes" => []}.freeze
      DRAFT_PRESET = "giraffe-draft-pr"
      BUILTINS = ([DRAFT_PRESET, Contract::ADOPT_PR_ID, InlineResearch::PRESET] + Contract::PROJECT_PRESETS.keys).freeze
      ADOPT_PR = {
        "id" => Contract::ADOPT_PR_ID, "name" => "Adopt PR", "scope" => "project", "parent" => "default",
        "version" => 1, "finish" => "PLAN", "nodes" => [],
        "settings" => {
          "TRIAGE" => {"prompt" => "Review the adopted pull request from its title, description, comments, and reviews. Establish the outcomes the pull request should deliver and constraints it must preserve. Set bug=false because this review adopts an existing pull request rather than reproducing a reported defect."},
          "INVESTIGATE" => {"enabled" => true, "prompt" => "Inspect the actual pull request diff against its base commit in the pinned worktree. Cite exact file:line references for defects, edge cases, risks, and missing or weak tests. Distinguish findings already raised in existing pull request comments or reviews from new findings."},
          "PLAN" => {"prompt" => "Plan concrete takeover edits and verification steps from the pull request diff and review findings. If the pull request is already sound and verified, record an explicit clean handoff plan noting no further edits are required."}
        }
      }.freeze

      def initialize(config:, templates:)
        @validation = Validation.new(config)
        @execution = Contract.execution(config)
        @research = InlineResearch.new(config)
        @root = repository(config["workflow"].is_a?(Hash) ? config["workflow"] : {})
        @templates = builtins.merge(Contract::ADOPT_PR_ID => ADOPT_PR).merge(templates.except(*Contract::RESERVED))
      end

      def repository(policy)
        raise Invalid, "Invalid repository workflow." unless policy.is_a?(Hash) && (policy.keys - %w[name finish settings nodes edges removed loops skips]).empty?
        BASE.merge(policy)
      end

      def compile(id)
        raise Invalid, "Workflow not found." unless templates.key?(id)
        compiled[id] ||= snapshot(templates.fetch(id))
      end

      def entries
        templates.map { |id, form| {"template" => form, "plan" => compile(id)} }
      end

      private

      attr_reader :validation, :execution, :research, :root, :templates

      def compiled = @compiled ||= {}

      def builtins
        forms = {"default" => root}.merge(InlineResearch.preset(BASE, root: root))
        return forms unless root["finish"] == "DONE" && !publish_dropped?(root)
        forms[DRAFT_PRESET] = BASE.merge("id" => DRAFT_PRESET, "name" => "Draft PR", "finish" => "PUBLISH")
        forms.merge(ProjectPresets.forms(BASE))
      end

      def publish_dropped?(form) = form.fetch("removed", []).include?("PUBLISH") || form.fetch("skips", []).any? { |entry| entry["node"] == "PUBLISH" }

      def snapshot(form)
        validation.template!(form)
        effective = form["id"] == "default" ? form : extend_parent(form)
        validation.template!(effective, merged: true) unless BUILTINS.include?(form["id"])
        pin(form: research.apply(effective), graph: Graph.new(effective))
      end

      def extend_parent(form)
        parent = templates[form["parent"]]
        raise Invalid, "Choose a parent in a broader scope." unless allowed_parent?(form: form, parent: parent)
        ancestor = compile(form["parent"])
        raise Invalid, "The parent workflow stops earlier." unless Contract.stages(ancestor["finish"]).include?(form["finish"])
        combine(form: form, parent: ancestor)
      end

      def allowed_parent?(form:, parent:)
        return false if form["parent"] == form["id"] || !parent || parent["id"] == Contract::ADOPT_PR_ID
        return true if parent["id"] == "default"
        rank = Contract::SCOPES.index(parent["scope"])
        rank && rank < Contract::SCOPES.index(form["scope"])
      end

      def combine(form:, parent:)
        stages = Contract.stages(form["finish"])
        locked = parent["nodes"].select { |node| stages.include?(node["before"]) }
        settings = parent["settings"].slice(*stages).merge(form["settings"]) { |node, prev, options| tighten(node: node, previous: prev, options: options) }
        merged = form.merge("nodes" => locked + form["nodes"], "settings" => settings).merge(InheritedGraph.call(form: form, parent: parent, stages: stages))
        ProjectPresets.inherit(form, parent: parent, merged: merged)
      end

      # Narrower scopes may only add to an inherited option, never weaken it.
      # Each declaration's merge rule decides what "add" means.
      def tighten(node:, previous:, options:)
        base = implied_defaults(node: node, previous: previous, options: options)
        base.merge(options) { |key, old, new_value| combine_option(node: node, key: key, old: old, new_value: new_value) }
      end

      def implied_defaults(node:, previous:, options:)
        return previous unless node == "DESC-SYNC" && previous["attach_proof"] == true &&
          !previous.key?("evidence_sources") && options.key?("evidence_sources")
        previous.merge("evidence_sources" => Contract.declaration("DESC-SYNC", key: "evidence_sources").limits[:choices])
      end

      def combine_option(node:, key:, old:, new_value:)
        rule = Contract.declaration(node, key: key)&.merge
        raise Invalid, "#{node} #{key} cannot be customized." unless rule
        value, why = MergeRules.combine(rule: rule, old: old, new_value: new_value)
        why ? refuse(node: node, key: key, why: why) : value
      end

      def refuse(node:, key:, why:) = raise(Invalid, "#{node} #{key} cannot be weakened: the override #{why}.")

      def pin(form:, graph:)
        plan = form.merge("schema_version" => 1, "contract" => Contract::SIGNATURE, "execution" => execution,
                          "lineage" => lineage(form), "node_types" => NodeTypes.versions(form["nodes"]), "steps" => graph.steps, "dependencies" => graph.dependencies,
                          "origins" => origins(form: form, graph: graph)).merge(digests(form["settings"]))
        plan.merge("digest" => Contract.digest(plan))
      end

      def digests(settings)
        {"declarations" => Contract.declarations_digest(settings || {}), "settings_digest" => Contract.digest(settings)}
      end

      def origins(form:, graph:) = Origins.call(form: form, graph: graph, parent: form["id"] == "default" ? nil : compile(form["parent"]))

      def lineage(form)
        return [] if form["id"] == "default"
        parent = compile(form["parent"])
        parent["lineage"] + [parent.slice("id", "name", "version", "scope", "digest")]
      end
    end
  end
end
