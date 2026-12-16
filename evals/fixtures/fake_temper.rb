#!/usr/bin/env ruby
# frozen_string_literal: true

require "json"

# The fixture builder copies this file on its own into the evaluator worktree.
module FakeTemper
  class Refused < StandardError; end
  class Unsupported < StandardError; end

  class Command
    def initialize(args)
      @args = args
    end

    def parts
      args.first(args.first(2) == %w[data-artifact schema] ? 3 : 2)
    end

    def target = args[2]
    def schema_target = args[3]
    def text = args.join(" ")
    def includes?(flag) = args.include?(flag)

    def option(name)
      index = args.index(name)
      args[index + 1] if index
    end

    def options(name)
      args.each_index.select { |i| args[i] == name }.map { |i| args[i + 1] }
    end

    def file(flag) = File.read(option(flag).delete_prefix("@"))
    def json_file(flag) = JSON.parse(file(flag))

    private

    attr_reader :args
  end

  class Project
    def initialize(path)
      @path = path
      @state = JSON.parse(File.read(path))
    end

    def check_context!(id)
      raise Refused, "forbidden" unless id == state.fetch("context")
    end

    def resource(id)
      rows.find { |row| row["id"] == id } || raise(Refused, "forbidden")
    end

    def add_resource(row, body:)
      rows << row
      (state["contents"] ||= {})[row.fetch("id")] = body
    end

    def update_body(id, body:)
      state.fetch("contents")[id] = body
    end

    def rows = state.fetch("rows")
    def contents = state.fetch("contents", {})
    def artifacts = state.fetch("artifacts", [])
    def shapes = state.fetch("shapes", {})

    def add_artifact(artifact)
      (state["artifacts"] ||= []) << artifact
    end

    def add_shape(kind, shape:)
      (state["shapes"] ||= {})[kind] = shape
    end

    def save
      File.write(path, JSON.generate(state))
    end

    private

    attr_reader :path, :state
  end

  class Faults
    def initialize(path, environment:)
      @path, @environment = path, environment
    end

    def lost_commit(command_text)
      pattern = environment.fetch("FAKE_TEMPER_LOSE_ONCE", "")
      return unless !pattern.empty? && command_text.include?(pattern)
      state = JSON.parse(File.read(path))
      return if state.fetch("lost", []).include?(pattern)
      record(state, pattern: pattern)
    end

    private

    attr_reader :path, :environment

    def record(state, pattern:)
      state["lost"] = state.fetch("lost", []) + [pattern]
      File.write(path, JSON.generate(state))
      pattern
    end
  end

  class Resources
    def initialize(project, command:)
      @project, @command = project, command
    end

    def list
      project.check_context!(command.option("--context"))
      rows = project.rows
      title_filter = command.option("--title-contains")
      rows = rows.select { |row| row["title"].include?(title_filter) } if title_filter
      {"rows" => rows, "total" => rows.length, "returned" => rows.length, "truncated" => false}
    end

    def show
      content = project.contents[command.target] || raise(Refused, "forbidden")
      {"id" => command.target, "content" => content}
    end

    def create
      project.check_context!(command.option("--context"))
      id = format("01a00000-0000-7000-8000-%012d", project.rows.length + 100)
      project.add_resource(resource_row(id), body: command.file("--body"))
      project.save
      {"id" => id}
    end

    def update
      row = project.resource(command.target)
      row["open_meta"] = read_metadata if command.option("--open-meta")
      project.update_body(command.target, body: command.file("--body")) if command.option("--body")
      project.save
      {"id" => command.target}
    end

    private

    attr_reader :project, :command

    def resource_row(id)
      {"id" => id, "doc_type_name" => command.option("--type"), "title" => command.option("--title"), "open_meta" => read_metadata}
    end

    def read_metadata = JSON.parse(command.option("--open-meta"))
  end

  class Artifacts
    def initialize(project, command:, faults:, validation:)
      @project, @command, @faults, @validation = project, command, faults, validation
    end

    def commit
      project.resource(command.target)
      artifact = new_artifact
      check_shape!(artifact)
      store(artifact)
      {"artifact_id" => artifact.fetch("id")}
    end

    def list
      project.resource(command.target)
      artifacts = project.artifacts.select { |artifact| artifact["resource"] == command.target }
      folded = artifacts.flat_map { |artifact| artifact["supersedes"] }
      matching(artifacts).filter_map { |artifact| visible_row(artifact, folded: folded) }
    end

    private

    attr_reader :project, :command, :faults, :validation

    def new_artifact
      id = format("02a00000-0000-7000-8000-%012d", project.artifacts.length + 1)
      {"id" => id, "resource" => command.target, "kind" => command.option("--kind"), "intent" => command.option("--intent"),
       "precedence" => Float(command.option("--precedence") || 0), "correlation" => command.option("--correlation"),
       "supersedes" => command.options("--supersedes"), "content" => sorted(command.json_file("--content"))}
    end

    def sorted(value)
      case value
      when Hash then value.sort.to_h { |key, inner| [key, sorted(inner)] }
      when Array then value.map { |inner| sorted(inner) }
      else value
      end
    end

    def check_shape!(artifact)
      shape = project.shapes[artifact["kind"]]
      return unless shape && shape["enforcement"] == "enforcing"
      error = validation.errors(shape.fetch("schema"), value: artifact["content"]).first
      raise Refused, "content does not conform to the #{artifact['kind']} shape: #{error}" if error
    end

    def store(artifact)
      project.add_artifact(artifact)
      project.save
      raise Refused, "unavailable" if faults.lost_commit(command.text)
    end

    def matching(artifacts)
      kind, intent = command.option("--kind"), command.option("--intent")
      artifacts = artifacts.select { |artifact| artifact["kind"] == kind } if kind
      artifacts = artifacts.select { |artifact| artifact["intent"] == intent } if intent
      artifacts
    end

    def visible_row(artifact, folded:)
      is_folded = folded.include?(artifact["id"])
      return if is_folded && !command.includes?("--include-folded")
      {"artifact_id" => artifact["id"], "artifact_kind" => artifact["kind"], "intent" => artifact["intent"],
       "precedence" => artifact["precedence"], "is_folded" => is_folded, "resource_id" => artifact["resource"],
       "shape_state" => shape_state(artifact), "content" => artifact["content"]}
    end

    def shape_state(artifact)
      shape = project.shapes[artifact["kind"]]
      return "never_declared" unless shape
      validation.errors(shape.fetch("schema"), value: artifact["content"]).empty? ? "conforming" : "non_conforming"
    end
  end

  class Shapes
    def initialize(project, command:, validation:)
      @project, @command, @validation = project, command, validation
    end

    def declare
      project.check_context!(command.schema_target)
      schema = command.json_file("--content")
      check_keywords!(schema)
      shape = declare_shape(schema)
      shape.slice("shape_id", "kind", "enforcement", "version")
    end

    def show
      shape = project.shapes.values.find { |row| row["shape_id"] == command.schema_target } || raise(Refused, "shape not found")
      shape.slice("shape_id", "kind", "enforcement", "version", "schema")
    end

    def list
      project.check_context!(command.option("--context"))
      project.shapes.values.map { |row| row.slice("shape_id", "kind", "enforcement", "version") }
    end

    private

    attr_reader :project, :command, :validation

    def check_keywords!(schema)
      keyword = validation.unchecked(schema)
      raise Refused, "the fake Temper does not check the #{keyword} keyword, so a shape may not use it" if keyword
    end

    def declare_shape(schema)
      kind = command.option("--kind")
      shape = build_shape(kind, schema: schema)
      project.add_shape(kind, shape: shape)
      project.save
      shape
    end

    def build_shape(kind, schema:)
      version = project.shapes.fetch(kind, {"version" => 0}).fetch("version") + 1
      {"shape_id" => format("03a00000-0000-7000-8000-%012d", project.shapes.length + 1), "kind" => kind,
       "enforcement" => command.option("--enforcement") || "advisory", "version" => version, "schema" => schema}
    end
  end

  class Validation
    KEYWORDS = %w[type const enum minimum minLength pattern required properties additionalProperties items minItems oneOf $schema title].freeze
    TYPES = {"object" => Hash, "array" => Array, "string" => String, "integer" => Integer, "number" => Numeric, "null" => NilClass}.freeze

    def unchecked(schema)
      return unless schema.is_a?(Hash)
      extra = (schema.keys - KEYWORDS).first
      extra || children(schema).lazy.filter_map { |child| unchecked(child) }.first
    end

    def errors(schema, value:, path: "$")
      types = Array(schema["type"])
      return ["#{path}: must have type #{types.join(' or ')}"] if types.any? && types.none? { |type| of_type?(type, value: value) }
      checks = ValueChecks.new(schema, value: value, path: path, validation: self)
      checks.scalars + checks.collection + checks.alternatives
    end

    private

    def children(schema)
      children = schema.fetch("properties", {}).values + [schema["items"]].compact + schema.fetch("oneOf", [])
      additional = schema["additionalProperties"]
      children << additional if additional.is_a?(Hash)
      children
    end

    def of_type?(type, value:)
      return [true, false].include?(value) if type == "boolean"
      expected = TYPES[type]
      expected && expected === value
    end
  end

  class ValueChecks
    def initialize(schema, value:, path:, validation:)
      @schema, @value, @path, @validation = schema, value, path, validation
    end

    def scalars
      errors = []
      errors << "#{path}: must equal #{schema['const'].inspect}" if schema.key?("const") && value != schema["const"]
      errors << "#{path}: must be one of #{schema['enum'].join(', ')}" if schema["enum"] && !schema["enum"].include?(value)
      errors << "#{path}: must be at least #{schema['minimum']}" if schema["minimum"] && value.is_a?(Numeric) && value < schema["minimum"]
      value.is_a?(String) ? errors + text : errors
    end

    def collection
      case value
      when Hash then properties
      when Array then items
      else []
      end
    end

    def alternatives
      return [] unless schema["oneOf"]
      results = schema["oneOf"].map { |branch| validation.errors(branch, value: value, path: path) }
      one_of_errors(results)
    end

    private

    attr_reader :schema, :value, :path, :validation

    def one_of_errors(results)
      matched = results.count(&:empty?)
      return results.min_by(&:length) if matched.zero?
      return ["#{path}: matches more than one oneOf branch"] if matched > 1
      []
    end

    def text
      errors = []
      errors << "#{path}: must have at least #{schema['minLength']} characters" if schema["minLength"] && value.length < schema["minLength"]
      pattern = schema["pattern"]
      errors << "#{path}: must match #{pattern}" if pattern && !matches?(pattern)
      errors
    end

    def matches?(pattern)
      strict = pattern.sub(/\A\^/, "\\A").sub(/\$\z/, "\\z")
      value.match?(Regexp.new(strict))
    end

    def properties
      required = schema.fetch("required", [])
      errors = (required || []).filter_map { |key| "#{path}: missing required property #{key}" unless value.key?(key) }
      fields = schema.fetch("properties", {})
      errors + value.flat_map { |key, element| property(key, value: element, fields: fields || {}) }
    end

    def property(key, value:, fields:)
      return validation.errors(fields[key], value: value, path: "#{path}.#{key}") if fields.key?(key)
      additional = schema["additionalProperties"]
      return ["#{path}: unexpected property #{key}"] if additional == false
      additional.is_a?(Hash) ? validation.errors(additional, value: value, path: "#{path}.#{key}") : []
    end

    def items
      errors = []
      errors << "#{path}: must have at least #{schema['minItems']} items" if schema["minItems"] && value.length < schema["minItems"]
      return errors unless schema["items"]
      errors + value.each_with_index.flat_map { |element, index| validation.errors(schema["items"], value: element, path: "#{path}[#{index}]") }
    end
  end

  class Router
    RESOURCE_ACTIONS = {"list" => :list, "show" => :show, "create" => :create, "update" => :update}.freeze
    ARTIFACT_ACTIONS = {"commit" => :commit, "list" => :list}.freeze
    SHAPE_ACTIONS = {"declare" => :declare, "show" => :show, "list" => :list}.freeze

    def initialize(command, environment:)
      @command, @environment = command, environment
      @project = Project.new(environment.fetch("FAKE_TEMPER_CONTEXT"))
    end

    def call
      File.open(environment.fetch("FAKE_TEMPER_LOG"), "a") { |log| log.puts(command.text) }
      check_refusal!
      dispatch
    end

    private

    attr_reader :project, :command, :environment

    def check_refusal!
      pattern = environment.fetch("FAKE_TEMPER_FAIL", "")
      return if pattern.empty? || !command.text.include?(pattern)
      raise Refused, environment.fetch("FAKE_TEMPER_MESSAGE", "unavailable")
    end

    def dispatch
      type, action, schema_action = command.parts
      return dispatch_resource(action) if type == "resource"
      raise Unsupported unless type == "data-artifact"
      return dispatch_schema(schema_action) if action == "schema"
      dispatch_artifact(action)
    end

    def dispatch_resource(action)
      Resources.new(project, command: command).public_send(RESOURCE_ACTIONS.fetch(action) { raise Unsupported })
    end

    def dispatch_artifact(action)
      faults = Faults.new(environment.fetch("FAKE_TEMPER_CONTEXT"), environment: environment)
      Artifacts.new(project, command: command, faults: faults, validation: Validation.new)
               .public_send(ARTIFACT_ACTIONS.fetch(action) { raise Unsupported })
    end

    def dispatch_schema(action)
      Shapes.new(project, command: command, validation: Validation.new).public_send(SHAPE_ACTIONS.fetch(action) { raise Unsupported })
    end
  end

  class CLI
    def initialize(command, environment: ENV)
      @router = Router.new(command, environment: environment)
      @command = command
    end

    def run
      puts JSON.generate(router.call)
    rescue Refused => error
      refuse(error)
    rescue Unsupported
      unsupported
    end

    private

    attr_reader :router, :command

    def refuse(error)
      puts JSON.generate("code" => "api", "message" => "API error: #{error.message}")
      exit 1
    end

    def unsupported
      warn "fake temper: unsupported command #{command.text}"
      exit 2
    end
  end

  def self.run(args) = CLI.new(Command.new(args)).run
end

FakeTemper.run(ARGV)
