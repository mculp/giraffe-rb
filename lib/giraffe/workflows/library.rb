# frozen_string_literal: true

require_relative "store"
require_relative "compiler"
require_relative "directory_loader"

module Giraffe
  module Workflows
    class Library
      def initialize(config)
        @config = config
        @store = Store.new(config)
      end

      def resolve(id = nil)
        chosen = id || "default"
        Compiler.new(config: config, templates: Contract::RESERVED.include?(chosen) ? {} : all_templates).compile(chosen)
      end

      def index(forms = store.read)
        files = file_templates
        templates = forms.merge(files)
        response = {"catalog" => editor_catalog, "revision" => revision(templates), "entries" => entries(templates, files: files)}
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
        forms, files = store.read, file_templates
        plan = admit(form, forms: forms, files: files)
        plan.merge("preview" => {"changes" => prerequisite_changes(form: form, forms: forms.merge(files), plan: plan)})
      end

      def save(form, expected:)
        forms = store.edit { |old| updated(old: old, form: form, expected: expected, files: file_templates) }
        index(forms)
      end

      private

      attr_reader :config, :store

      def file_templates = DirectoryLoader.load(config.workflow_dirs)
      def all_templates = store.read.merge(file_templates)

      # The panel copies a read-only entry before editing it.
      def entries(templates, files:)
        rows = Compiler.new(config: config, templates: templates).entries
        rows.map { |row| files.key?(row["template"]["id"]) ? row.merge("read_only" => true) : row }
      end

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
      def admit(form, forms:, files:)
        check!(form, forms: forms, files: files)
        build(form, forms: forms.merge(files)).compile(form["id"])
      end

      def check!(form, forms:, files:)
        Validation.new(config).template!(form)
        check_editable!(form["id"], forms: forms, files: files)
        check_version!(form, previous: forms[form["id"]], count: forms.size)
      end

      def check_editable!(id, forms:, files:)
        raise Invalid, "Copy a file-backed workflow to edit it." if files.key?(id)
        raise Invalid, "Copy a built-in workflow to edit it." if builtin?(id, forms: forms) || Contract::RESERVED.include?(id)
      end

      def check_version!(form, previous:, count:)
        raise Invalid, "Use up to 32 saved workflows per repository." unless previous || count < 32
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

      def updated(old:, form:, expected:, files:)
        raise Conflict unless expected == revision(old.merge(files))
        admit(form, forms: old, files: files)
        new_forms = old.merge(form["id"] => form.merge("version" => form["version"] + 1))
        index(new_forms)
        new_forms
      end

      def build(form, forms:) = Compiler.new(config: config, templates: forms.merge(form["id"] => form))
    end
  end
end
