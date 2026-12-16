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
        id ||= "default"
        Compiler.new(@config, Contract::RESERVED.include?(id) ? {} : @store.read).compile(id)
      end

      def index(forms = @store.read)
        response = {"catalog" => Contract.catalog(@config), "revision" => revision(forms), "entries" => Compiler.new(@config, forms).entries}
        raise Invalid, "The workflow library is too large for the panel." if JSON.generate(response).bytesize > 900_000
        response
      end

      def choices
        index["entries"].map { |entry| entry["plan"].slice("id", "name", "scope", "version", "finish", "digest") }
      rescue Error, SystemCallError
        # A damaged library must not prevent inspection of an existing run.
        []
      end

      def validate(form)
        forms = @store.read
        check!(form, forms)
        build(form, forms).compile(form["id"])
      end

      def save(form, expected)
        forms = @store.edit { |old| updated(old, form, expected) }
        index(forms)
      end

      private

      def revision(forms)
        identity = @config.data.slice("github_repo", "repo", "runs_dir", "workflow")
        Contract.digest([identity, Contract.catalog(@config), Contract.execution(@config), forms])
      end

      def check!(form, forms)
        Validation.new(@config).template!(form)
        raise Invalid, "Copy a built-in workflow to edit it." if builtin?(form["id"], forms) || Contract::RESERVED.include?(form["id"])
        previous = forms[form["id"]]
        raise Invalid, "Use up to 32 saved workflows per repository." unless previous || forms.size < 32
        raise Conflict unless form["version"] == (previous ? previous["version"] : 0)
      end

      def builtin?(id, forms)
        id == "default" || ([Compiler::DRAFT_PRESET] + Contract::PROJECT_PRESETS.keys).include?(id) && !forms.key?(id)
      end

      def updated(old, form, expected)
        raise Conflict unless expected == revision(old)
        check!(form, old)
        new_forms = old.merge(form["id"] => form.merge("version" => form["version"] + 1))
        index(new_forms)
        new_forms
      end

      def build(form, forms) = Compiler.new(@config, forms.merge(form["id"] => form))
    end
  end
end
