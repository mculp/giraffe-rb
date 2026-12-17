# frozen_string_literal: true

require_relative "contract"

module Giraffe
  module Workflows
    # Built-in project-scoped workflow definitions and inheritance of their pinned project mode.
    module ProjectPresets
      def self.forms(base)
        {Contract::PROTOTYPE_PRESET => prototype(base), Contract::STACK_PRESET => stack(base)}
      end

      def self.prototype(base)
        base.merge("id" => Contract::PROTOTYPE_PRESET, "name" => "Project Prototype", "finish" => "DONE", "project_mode" => "prototype", "settings" => {
          "TRIAGE" => {"prompt" => "This run implements every issue in the Linear project in one pull request."},
          "PLAN" => {"prompt" => "Plan one coordinated change covering every project issue."},
          "BUILD" => {"prompt" => "Implement every project issue in this one working tree and pull request."}
        })
      end

      def self.stack(base)
        base.merge("id" => Contract::STACK_PRESET, "name" => "Project Stack", "finish" => "DONE", "project_mode" => "stack",
                   "settings" => {"TRIAGE" => {"prompt" => "This issue is one pull request in a Linear project stack."}})
      end

      def self.inherit(form, parent:, merged:)
        own, inherited = form["project_mode"], parent["project_mode"]
        raise Invalid, "A workflow cannot change its project mode." if own && inherited && own != inherited
        (own || inherited) ? merged.merge("project_mode" => own || inherited) : merged
      end

      def self.validate_mode!(form)
        mode = form["project_mode"]
        return if mode.nil?
        raise Invalid, "Choose a valid project mode." unless Contract::PROJECT_MODES.include?(mode)
        raise Invalid, "Project workflows must finish with delivery." unless form["finish"] == "DONE"
      end
    end
  end
end
