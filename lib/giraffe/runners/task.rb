# frozen_string_literal: true

require_relative "tool_profile"

module Giraffe
  module Runners
    # What a runner is asked to do: the step it is for, what to say, the shape the answer must take, where it may
    # look, whether it may edit there, the most it may spend, and anything more it may use. Left unsaid, a runner
    # only reads, and uses nothing more.
    Task = Data.define(:step, :prompt, :schema, :cwd, :writable, :budget_usd, :profile, :model, :max_turns) do
      # Preserve the existing runner protocol when the role selects its own model or turn limit.
      def to_h
        members.each_with_object({}) do |key, out|
          value = public_send(key)
          out[key] = value unless value.nil? && Task::OPTIONAL.include?(key)
        end
      end
    end

    Task::DEFAULTS = {writable: false, profile: ToolProfile::NONE, model: nil, max_turns: nil}.freeze
    Task::OPTIONAL = %i[model max_turns].freeze

    class << Task
      alias_method :raw_new, :new
      def new(**attrs) = raw_new(**Task::DEFAULTS.merge(attrs))
    end
  end
end
