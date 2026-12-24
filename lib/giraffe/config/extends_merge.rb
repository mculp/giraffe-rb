# frozen_string_literal: true

module Giraffe
  class Config
    # Merges a child configuration layer over its parent: lists and maps named here accumulate, other keys replace.
    module ExtendsMerge
      ADDITIVE_ARRAYS = %w[instructions ignored_checks shell_writes shell_domains screen_check_paths workflow_models].freeze
      SHALLOW_HASHES = %w[models check_env workflow_checks workflow_tools].freeze

      def self.merge(base:, override:)
        base.merge(override) { |key, old, fresh| combine(key: key, old: old, fresh: fresh) }
      end

      def self.combine(key:, old:, fresh:)
        return merge_skills(old: old, fresh: fresh) if key == "skills"
        return (old + fresh).uniq if ADDITIVE_ARRAYS.include?(key) && [old, fresh].all?(Array)
        return old.merge(fresh) if SHALLOW_HASHES.include?(key) && [old, fresh].all?(Hash)
        fresh
      end

      def self.merge_skills(old:, fresh:)
        return fresh unless [old, fresh].all?(Hash)
        old.merge(fresh) { |_role, prev, added| [prev, added].all?(Array) ? (prev + added).uniq : added }
      end
      private_class_method :combine, :merge_skills
    end
  end
end
