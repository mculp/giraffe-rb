# frozen_string_literal: true

require_relative "store"
require_relative "compiler"

module Giraffe
  module Workflows
    class Library
      def initialize(config)
        @config = config
        @store = Store.new(config)
      end

      def resolve(id = nil)
        chosen = id || "default"
        Compiler.new(config: config, templates: Contract::RESERVED.include?(chosen) ? {} : store.read).compile(chosen)
      end

      def index(forms = store.read)
        response = {"catalog" => editor_catalog, "revision" => revision(forms), "entries" => Compiler.new(config: config, templates: forms).entries}
        raise Invalid, "The workflow library is too large for the panel." if JSON.generate(response).bytesize > 900_000
        response
      end

      def choices
        index["entries"].map { |entry| entry["plan"].slice("id", "name", "scope", "version", "finish", "digest") }
      rescue Error, SystemCallError
        # A damaged library must not prevent inspection of an existing run.
        []
      end

      # The editor's check. Returns the compiled draft plus a "preview" of how its prerequisites differ from
      # the saved template (or, for a new one, from its parent), per downstream stage. Nothing is saved.
      def validate(form)
        forms = store.read
        plan = admit(form, forms: forms)
        plan.merge("preview" => {"changes" => prerequisite_changes(form: form, forms: forms, plan: plan)})
      end

      def save(form, expected:)
        forms = store.edit { |old| updated(old: old, form: form, expected: expected) }
        index(forms)
      end

      private

      attr_reader :config, :store

      # The panel mirrors the graph rules for instant feedback; these are the limits it mirrors.
      def editor_catalog
        Contract.catalog(config).merge("optional_stages" => Contract::OPTIONAL_STAGES,
                                       "requirements" => GraphRules.requirements,
                                       "conditional_gates" => {"DONE" => Contract.gates("DONE")},
                                       "max_edges" => Contract::MAX_EDGES, "max_loops" => Contract::MAX_LOOPS)
      end

      def revision(forms)
        identity = config.data.slice("github_repo", "repo", "runs_dir", "workflow")
        Contract.digest([identity, Contract.catalog(config), Contract.execution(config), forms])
      end

      # The one validation entry point for the editor's check and for save. It reads only the template store
      # and never touches a run's pinned snapshot.
      def admit(form, forms:)
        check!(form, forms: forms)
        build(form, forms: forms).compile(form["id"])
      end

      def check!(form, forms:)
        Validation.new(config).template!(form)
        raise Invalid, "Copy a built-in workflow to edit it." if builtin?(form["id"], forms: forms) || Contract::RESERVED.include?(form["id"])
        previous = forms[form["id"]]
        raise Invalid, "Use up to 32 saved workflows per repository." unless previous || forms.size < 32
        raise Conflict unless form["version"] == (previous ? previous["version"] : 0)
      end

      def prerequisite_changes(form:, forms:, plan:)
        base = forms.key?(form["id"]) ? form["id"] : form["parent"]
        before = Compiler.new(config: config, templates: forms).compile(base)["dependencies"]
        plan["steps"].filter_map { |stage| change(stage: stage, old: before[stage], fresh: plan["dependencies"][stage]) }
      rescue Invalid
        # No saved baseline to compare with; the draft is still valid.
        []
      end

      def change(stage:, old:, fresh:)
        return if old.nil? && fresh.empty?
        gained, lost = fresh - (old || []), (old || []) - fresh
        return if gained.empty? && lost.empty?
        {"stage" => stage, "change" => gained.empty? ? "lost" : lost.empty? ? "gained" : "changed", "gained" => gained, "lost" => lost}
      end

      def builtin?(id, forms:)
        id == "default" || ([Compiler::DRAFT_PRESET] + Contract::PROJECT_PRESETS.keys).include?(id) && !forms.key?(id)
      end

      def updated(old:, form:, expected:)
        raise Conflict unless expected == revision(old)
        admit(form, forms: old)
        new_forms = old.merge(form["id"] => form.merge("version" => form["version"] + 1))
        index(new_forms)
        new_forms
      end

      def build(form, forms:) = Compiler.new(config: config, templates: forms.merge(form["id"] => form))
    end
  end
end
