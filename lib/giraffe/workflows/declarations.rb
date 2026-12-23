# frozen_string_literal: true

module Giraffe
  module Workflows
    # What an existing node lets a workflow vary. Declarations can only add
    # requirements or choose among trusted values; policy, permissions and
    # completion evidence stay engine-owned and are never declarable.
    module Declarations
      OPTION_TYPES = %w[instructions input tool validation_rule output_format extra_evidence].freeze
      ADDITIVE_MERGES = %w[concat union or].freeze
      LABELS = {"prompt" => "Instructions", "model" => "Model", "budget" => "Budget (USD)",
                "required_sections" => "Required sections", "output_format" => "Output format",
                "tools" => "Registered tools", "enabled" => "Run this step", "attach_proof" => "Attach proof",
                "evidence_sources" => "Evidence inputs", "proof_format" => "Proof format"}.freeze

      Declaration = Struct.new(:node, :key, :type, :limits, :merge, keyword_init: true)

      NODE_EXTENSIONS = [
        # An explicit false declines the stage, which leaving it unset does not.
        Declaration.new(node: "INVESTIGATE", key: "enabled", type: "input", limits: {boolean: true, explicit_off: true}, merge: "or"),
        Declaration.new(node: "PLAN", key: "required_sections", type: "validation_rule", limits: {max: 8, item_max: 80}, merge: "union"),
        Declaration.new(node: "PLAN", key: "output_format", type: "output_format", limits: {choices: %w[standard detailed]}, merge: "pin"),
        Declaration.new(node: "PLAN", key: "tools", type: "tool", limits: {tools: true, read_only: true, max: 4}, merge: "union"),
        Declaration.new(node: "DESC-SYNC", key: "prompt", type: "instructions", limits: {max: 2000}, merge: "concat"),
        Declaration.new(node: "DESC-SYNC", key: "attach_proof", type: "extra_evidence", limits: {boolean: true}, merge: "or"),
        Declaration.new(node: "DESC-SYNC", key: "evidence_sources", type: "input",
                        limits: {choices: %w[verification validation browser_review], multi: true}, merge: "union"),
        Declaration.new(node: "DESC-SYNC", key: "proof_format", type: "output_format", limits: {choices: %w[bullets checklist]}, merge: "pin"),
        Declaration.new(node: "DESC-SYNC", key: "tools", type: "tool", limits: {tools: true, read_only: true, max: 4}, merge: "union")
      ].freeze

      def self.build(model_stages)
        (model_stages.flat_map { |node| model_options(node) } + NODE_EXTENSIONS).freeze
      end

      def self.model_options(node)
        [Declaration.new(node: node, key: "prompt", type: "instructions", limits: {max: 2000}, merge: "concat"),
         Declaration.new(node: node, key: "model", type: "input", limits: {models: true}, merge: "pin"),
         Declaration.new(node: node, key: "budget", type: "input", limits: {budget: true}, merge: "cap")]
      end

      def self.entry(decl)
        {"node" => decl.node, "key" => decl.key, "label" => LABELS.fetch(decl.key) { decl.key.tr("_", " ").capitalize },
         "type" => decl.type, "limits" => decl.limits.transform_keys(&:to_s), "merge" => decl.merge,
         "additive" => ADDITIVE_MERGES.include?(decl.merge)}
      end
    end
  end
end
