# frozen_string_literal: true

module PrGraph
  class StoreSchema
    Branch = Data.define(:name, :spec, :envelope, :lookup, :extra)
    SIMPLE_KEYWORDS = {"type" => "type", "const" => "const", "enum" => "enum", "minimum" => "minimum", "min_length" => "minLength"}.freeze

    def self.object(properties, optional: {})
      {"type" => "object", "required" => properties.keys, "properties" => properties.merge(optional), "additionalProperties" => false}
    end

    def self.transition(branches)
      object({"transition_id" => {"type" => "string", "pattern" => Shapes::PATTERNS.fetch("uuid")},
              "events" => {"type" => "array", "minItems" => 1, "items" => {"oneOf" => branches}}})
    end

    def self.branch(input)
      required = input.envelope.fetch("required") + input.spec.fetch("required")
      fields = input.envelope.fetch("properties").merge(input.extra).merge(input.spec.fetch("properties"))
      translated = required.to_h { |key| [key, {}] }.merge(fields).transform_values { |rules| rule(rules, lookup: input.lookup) }
      translated["e"] = {"type" => "string", "const" => input.name}
      {"type" => "object", "required" => required, "properties" => translated, "additionalProperties" => false}
    end

    def self.rule(rules, lookup:)
      rules.each_with_object({}) { |(key, value), schema| schema.merge!(keyword(key, value: value, lookup: lookup)) }
    end

    def self.format(name, lookup:)
      return {"pattern" => Shapes::PATTERNS.fetch(name)} if Shapes::PATTERNS.key?(name)
      return lookup.fetch(name) if lookup.key?(name)
      raise ArgumentError, "the contracts use a format with no shape: #{name}"
    end

    def self.keyword(key, value:, lookup:)
      return {SIMPLE_KEYWORDS.fetch(key) => value} if SIMPLE_KEYWORDS.key?(key)
      return {"items" => rule(value, lookup: lookup)} if key == "items"
      return format(value, lookup: lookup) if key == "format"
      raise ArgumentError, "the contracts use a rule with no shape: #{key}"
    end
    private_class_method :keyword
  end

  class StoreShapes
    def initialize(execution, artifact:, failure:, options:)
      @execution, @artifact, @failure, @options = execution, artifact, failure, options
      nodes = execution.dig("graph", "nodes")
      @lookup = {"node" => node_rule(nodes), "node_or_orchestrator" => node_rule(nodes + ["ORCHESTRATOR"]), "artifact_family" => {"enum" => families}}
    end

    def build
      kinds = log_kinds.merge(Shapes::MANIFEST => manifest, Shapes::HARNESS => harness).merge(extra_kinds)
      families.each { |family| kinds[Shapes.family_kind(family)] = family_schema(family) }
      kinds[Shapes::HARNESS_LIVE] = StoreSchema.object(kinds.fetch(Shapes::HARNESS).fetch("properties").slice(*Shapes::HARNESS_LIVE_FIELDS))
      kinds.transform_values { |schema| titled(schema) }
    end

    private

    attr_reader :execution, :artifact, :failure, :lookup, :options

    # A core stage, or the id of a node the run's workflow added.
    def node_rule(names)
      options.fetch(:added_nodes) ? {"oneOf" => [{"enum" => names}, {"pattern" => Shapes::PATTERNS.fetch("added_node")}]} : {"enum" => names}
    end

    def extra_kinds
      options.fetch(:extras) ? {Shapes::TOOL_OUTPUT => tool_output, Shapes::CALL_LOG => call_log} : {}
    end

    def families = artifact.fetch("families").keys

    def log_kinds
      {Shapes::EVENT_LOG => StoreSchema.transition(execution_branches), Shapes::ARTIFACT_LOG => StoreSchema.transition(artifact_branches),
       Shapes::FAILURE_LOG => StoreSchema.transition(failure_branches)}
    end

    def execution_branches
      execution.fetch("events").map do |name, spec|
        branch(name, spec: spec, envelope: execution.fetch("envelope"), extra: execution.fetch("common_properties"))
      end
    end

    def artifact_branches
      artifact.fetch("events").map { |name, spec| branch(name, spec: spec, envelope: artifact.fetch("envelope")) }
    end

    def failure_branches
      envelope = {"required" => failure.dig("envelope", "required"), "properties" => execution.dig("envelope", "properties")}
      failure.fetch("events").map do |name, spec|
        branch(name, spec: {"required" => spec.fetch("required"), "properties" => {}}, envelope: envelope)
      end
    end

    def branch(name, spec:, envelope:, extra: {})
      StoreSchema.branch(StoreSchema::Branch.new(name: name, spec: spec, envelope: envelope, lookup: lookup, extra: extra))
    end

    def family_schema(family)
      record = branch("artifact", spec: artifact.dig("events", "artifact"), envelope: artifact.fetch("envelope"))
      family_record = record.merge("properties" => record.fetch("properties").merge("family" => {"const" => family}))
      StoreSchema.object({"record" => family_record, "content" => {"type" => "string"}})
    end

    def manifest = StoreSchema.object({"name" => {"type" => "string", "minLength" => 1}, "text" => {"type" => "string"}})

    def tool_output
      StoreSchema.object({"name" => {"type" => "string", "pattern" => Shapes::PATTERNS.fetch("tool_output_name")},
                          "sha256" => {"type" => "string", "pattern" => Shapes::PATTERNS.fetch("sha256")},
                          "text" => {"type" => "string"}})
    end

    def call_log
      StoreSchema.object({"seq" => {"type" => "integer", "minimum" => 1},
                          "digest" => {"type" => "string", "pattern" => Shapes::PATTERNS.fetch("sha256")},
                          "entry" => {"type" => "object"}})
    end

    def harness
      fields = harness_identity.merge("config" => {"type" => "object"}, "ticket" => {"type" => "object"},
                                       "status" => {"type" => "string"}, "questions" => {"type" => "array"},
                                       "answers" => {"type" => "object"}, "created_at" => {"type" => "string"},
                                       "error" => {"type" => ["string", "null"]}, "runtime" => {"type" => "object"})
      StoreSchema.object(fields, optional: Shapes::HIERARCHY_PROPERTIES)
    end

    def harness_identity
      {"version" => {"const" => 1}, "run_id" => {"type" => "string", "pattern" => Shapes::PATTERNS.fetch("uuid")},
       "revision" => {"type" => "integer", "minimum" => 1}, "session" => {"type" => "string"}}
    end

    def titled(schema)
      {"$schema" => Shapes::DIALECT, "title" => "giraffe run store #{Digest::SHA256.hexdigest(JSON.generate(schema))[0, 16]}"}.merge(schema)
    end
  end
end
