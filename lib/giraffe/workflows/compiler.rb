# frozen_string_literal: true

require_relative "validation"
require_relative "graph"

module Giraffe
  module Workflows
    # Template inheritance is additive. A project may stop earlier, and
    # instructions accumulate. A derived template cannot remove an ancestor's
    # check, widen its budget, or swap a model an ancestor explicitly pinned.
    class Compiler
      BASE = {"id" => "default", "name" => "Giraffe", "scope" => "repository", "parent" => "default",
              "version" => 1, "finish" => "DONE", "settings" => {}, "nodes" => []}.freeze
      DRAFT_PRESET = "giraffe-draft-pr"

      def initialize(config, templates)
        @validation = Validation.new(config)
        @execution = Contract.execution(config)
        @root = repository(config["workflow"] || {})
        @templates = builtins.merge(templates)
      end

      def repository(policy)
        raise Invalid, "Invalid repository workflow." unless policy.is_a?(Hash) && (policy.keys - %w[name finish settings nodes]).empty?
        BASE.merge(policy)
      end

      def compile(id)
        raise Invalid, "Workflow not found." unless @templates.key?(id)
        @compiled ||= {}
        @compiled[id] ||= snapshot(@templates.fetch(id))
      end

      def entries
        @templates.map { |id, form| {"template" => form, "plan" => compile(id)} }
      end

      private

      def builtins
        forms = {"default" => @root}
        return forms unless @root["finish"] == "DONE"
        forms[DRAFT_PRESET] = BASE.merge("id" => DRAFT_PRESET, "name" => "Draft PR", "finish" => "PUBLISH")
        project_presets.each { |id, form| forms[id] = form }
        forms
      end

      def project_presets
        {Contract::PROTOTYPE_PRESET => prototype_preset, Contract::STACK_PRESET => stack_preset}
      end

      def prototype_preset
        BASE.merge("id" => Contract::PROTOTYPE_PRESET, "name" => "Project Prototype", "finish" => "DONE", "settings" => {
          "TRIAGE" => {"prompt" => "This run implements every issue in the Linear project in one pull request."},
          "PLAN" => {"prompt" => "Plan one coordinated change covering every project issue."},
          "BUILD" => {"prompt" => "Implement every project issue in this one working tree and pull request."}
        })
      end

      def stack_preset
        BASE.merge("id" => Contract::STACK_PRESET, "name" => "Project Stack", "finish" => "DONE",
                   "settings" => {"TRIAGE" => {"prompt" => "This issue is one pull request in a Linear project stack."}})
      end

      def snapshot(form)
        @validation.template!(form)
        effective = form["id"] == "default" ? form : extend_parent(form)
        @validation.template!(effective)
        graph = Graph.new(effective)
        pin(effective, graph)
      end

      def extend_parent(form)
        parent = @templates[form["parent"]]
        raise Invalid, "Choose a parent in a broader scope." unless allowed_parent?(form, parent)
        ancestor = compile(form["parent"])
        raise Invalid, "The parent workflow stops earlier." unless Contract.stages(ancestor["finish"]).include?(form["finish"])
        combine(form, ancestor)
      end

      def allowed_parent?(form, parent)
        return false if form["parent"] == form["id"] || !parent
        return true if parent["id"] == "default"
        rank = Contract::SCOPES.index(parent["scope"])
        rank && rank < Contract::SCOPES.index(form["scope"])
      end

      def combine(form, parent)
        stages = Contract.stages(form["finish"])
        locked = parent["nodes"].select { |node| stages.include?(node["before"]) }
        settings = parent["settings"].slice(*stages).merge(form["settings"]) { |_, prev, options| tighten(prev, options) }
        form.merge("nodes" => locked + form["nodes"], "settings" => settings)
      end

      def tighten(previous, options)
        previous.merge(options) do |key, old, new_value|
          next [old, new_value].join("\n") if key == "prompt"
          raise Invalid, "A parent pins the model or a lower budget." if key == "model" ? old != new_value : old < new_value
          new_value
        end
      end

      def pin(form, graph)
        plan = form.merge("schema_version" => 1, "contract" => Contract::SIGNATURE,
                          "execution" => @execution, "lineage" => lineage(form),
                          "steps" => graph.steps, "dependencies" => graph.dependencies)
        plan.merge("digest" => Contract.digest(plan))
      end

      def lineage(form)
        return [] if form["id"] == "default"
        parent = compile(form["parent"])
        parent["lineage"] + [parent.slice("id", "name", "version", "scope", "digest")]
      end
    end
  end
end
