# frozen_string_literal: true

require "json"
require "digest"
require_relative "../errors"
require_relative "declarations"
require_relative "../../../scripts/content_scan"

module Giraffe
  module Workflows
    class Invalid < Error; end
    class Conflict < Error; end

    # V1 can extend the trusted ticket workflow without inventing new writers,
    # model tools, shell commands, evidence contracts or red edges.
    module Contract
      ROOT = File.expand_path("../../../references", __dir__)
      STAGES = %w[TRIAGE WORKTREE INVESTIGATE REPRODUCE PLAN BUILD VERIFY PUBLISH
                  CI-WATCH BOT-FEEDBACK VALIDATE REVIEW-APP DESC-SYNC DONE].freeze
      GOALS = {"PLAN" => "planned", "VERIFY" => "verified", "PUBLISH" => "draft_pr", "DONE" => "delivered"}.freeze
      SCOPES = %w[repository project personal].freeze
      MODEL_STAGES = %w[TRIAGE INVESTIGATE REPRODUCE PLAN BUILD VERIFY PUBLISH].freeze
      OPTION_TYPES = Declarations::OPTION_TYPES
      Declaration = Declarations::Declaration
      DECLARATIONS = Declarations.build(MODEL_STAGES)
      DECLARED_NODES = DECLARATIONS.map(&:node).uniq.freeze

      def self.declarations(node) = DECLARATIONS.select { |d| d.node == node }

      # With settings, only the declarations those settings use are digested, so an engine upgrade that adds or changes
      # an unrelated option does not invalidate a run that never used it.
      def self.declarations_digest(settings = nil)
        used = settings ? DECLARATIONS.select { |d| settings.is_a?(Hash) && settings[d.node].is_a?(Hash) && settings[d.node].key?(d.key) } : DECLARATIONS
        digest(used.map(&:to_h))
      end

      def self.declaration(node, key) = DECLARATIONS.find { |d| d.node == node && d.key == key }

      GRAPH = JSON.parse(File.read("#{ROOT}/execution-contract-v1.json")).fetch("graph")
      POLICY = JSON.parse(File.read("#{ROOT}/coordinator-policy-v1.json"))
      DEPENDENCIES = GRAPH.fetch("dependencies").slice(*STAGES).freeze
      BEFORE = {"approval" => STAGES, "question" => STAGES, "check" => STAGES.drop(3), "tool" => %w[VERIFY PUBLISH],
                "review" => %w[VERIFY PUBLISH], "custom" => STAGES.drop(2)}.freeze
      PROTOTYPE_PRESET = "giraffe-project-prototype"
      STACK_PRESET = "giraffe-project-stack"
      PROJECT_PRESETS = {PROTOTYPE_PRESET => "prototype", STACK_PRESET => "stack"}.freeze
      PROJECT_MODES = %w[prototype stack].freeze
      PRE_CUSTOM_BEFORE = BEFORE.except("custom").freeze
      PRE_TOOL_BEFORE = PRE_CUSTOM_BEFORE.except("tool").freeze
      NODE_ID = /\Aw-[a-z0-9-]{1,48}\z/
      TEMPLATE_ID = /\A[a-z0-9][a-z0-9_-]{0,63}\z/
      ADOPT_PR_ID = "adopt-pr"
      RESERVED = %w[default adopt-pr].freeze
      MAX_NODES = 24

      def self.canonical(value)
        case value
        when Hash then value.sort.to_h.transform_values { |v| canonical(v) }
        when Array then value.map { |v| canonical(v) }
        else value
        end
      end

      def self.digest(value) = Digest::SHA256.hexdigest(JSON.generate(canonical(value)))
      SIGNATURE = digest([GRAPH, POLICY, BEFORE, STAGES]).freeze
      PRE_CUSTOM_SIGNATURE = digest([GRAPH, POLICY, PRE_CUSTOM_BEFORE, STAGES]).freeze
      DRAFT_STAGES = STAGES.take(STAGES.index("PUBLISH") + 1).freeze
      PRE_TOOL_SIGNATURE = digest([GRAPH, POLICY, PRE_TOOL_BEFORE, STAGES]).freeze
      PRE_DELIVERY_SIGNATURE = digest([GRAPH, POLICY, PRE_TOOL_BEFORE.merge("approval" => DRAFT_STAGES, "question" => DRAFT_STAGES,
                                                                            "check" => DRAFT_STAGES.drop(3)), DRAFT_STAGES]).freeze

      CONDITIONAL_STAGES = GRAPH.fetch("conditional_gates", {}).values.flatten.map { |gate| gate.fetch("node") }.uniq.freeze

      def self.project_mode(workflow)
        return PROJECT_PRESETS[workflow] unless workflow.is_a?(Hash)
        workflow["project_mode"] || PROJECT_PRESETS[workflow["id"]]
      end

      def self.compatible?(plan)
        plan["contract"] == SIGNATURE || plan["contract"] == PRE_CUSTOM_SIGNATURE || plan["contract"] == PRE_TOOL_SIGNATURE ||
          (plan["contract"] == PRE_DELIVERY_SIGNATURE && DRAFT_STAGES.include?(plan["finish"]))
      end

      # Trusted tools as the UI may see them: never argv.
      def self.tools(config)
        (config["workflow_tools"] || {}).to_h do |label, tool|
          [label, {"label" => label, "version" => tool["version"], "role" => tool["role"],
                   "inputs" => tool["inputs"], "outputs" => tool["outputs"],
                   "capabilities" => tool["capabilities"], "limits" => tool["limits"]}.compact]
        end
      end

      # A catalog label can stay the same while its trusted executable changes.
      # Bind the actual checks and model limits without disclosing argv to the UI.
      def self.execution(config)
        keys = %w[runner model models workflow_models call_budget_usd run_budget_usd checks workflow_checks lint screen_checks spec_command sandbox_checks]
        keys.concat(%w[proof_command review_app_command review_app_seed workflow_tools].select { |key| config[key] })
        keys << "checkout_hooks" if config["checkout_hooks"]
        digest(keys.map { |key| [key, config[key]] })
      end

      # The goal and everything it transitively depends on, in executable order.
      def self.stages(goal)
        raise Invalid, "Choose a valid stopping point." unless STAGES.include?(goal)
        needed = [goal]
        # Conditional gates are scheduled with their target; policy decides at run time whether they execute.
        needed.each { |node| needed.concat((DEPENDENCIES.fetch(node, []) + gates(node)) - needed) }
        STAGES.select { |node| needed.include?(node) }
      end

      def self.gates(node) = GRAPH.fetch("conditional_gates", {}).fetch(node, []).map { |gate| gate.fetch("node") }

      def self.checks(config)
        configured = config["checks"].each_with_index.to_h { |args, i| ["Check #{i + 1}", args] }
        configured.merge(config["workflow_checks"] || {})
      end

      def self.check_names(config)
        names = checks(config)
        named = (config["workflow_checks"] || {}).values
        names.reject { |label, argv| label.match?(/\ACheck \d+\z/) && named.include?(argv) }.keys
      end

      def self.models(config) = [config["model"], *config["models"]&.values, *config["workflow_models"]].compact.uniq

      def self.catalog(config)
        {"schema_version" => 1, "stages" => STAGES, "dependencies" => DEPENDENCIES, "before" => BEFORE,
         "goals" => GOALS.keys, "max_nodes" => MAX_NODES, "checks" => check_names(config),
         "tools" => tools(config).values,
         "models" => models(config), "call_budget_usd" => config["call_budget_usd"], "model_stages" => MODEL_STAGES,
         "declarations" => DECLARATIONS.map { |d| Declarations.entry(d) }}
      end
    end
  end
end
