# frozen_string_literal: true

require_relative "../config/profile_loader"
require_relative "check"

module Giraffe
  class Doctor
    # Verifies every declared instructions and skills file exists on disk and stays within the 64 KB cap.
    class ProfileChecks
      def self.for_loaded(data)
        entries = data.fetch("profiles", {}).values.flatten
        missing = entries.filter_map { |entry| entry["path"] unless File.file?(entry["path"].to_s) }
        return Check.pass("profiles", summary: "All #{entries.size} instruction and skill file(s) exist") if missing.empty?
        Check.fail("profiles", summary: "Missing instruction or skill file(s)", detail: missing.join(", "), fix: "Restore missing profile files or update config")
      end

      def initialize(data:, root:)
        @data, @root = data, root
        @entries, @errors = [], []
      end

      def call
        check_group("instructions", paths: data.fetch("instructions", []))
        check_skills(data.fetch("skills", {}))
        result
      end

      private

      attr_reader :data, :root, :entries, :errors

      def result
        return Check.fail("profiles", summary: "Invalid or missing instruction/skill file(s)", detail: errors.join("; "), fix: "Fix instructions/skills paths in config") if errors.any?
        summary = entries.empty? ? "No instructions or skills configured" : "All #{entries.size} instruction and skill file(s) exist"
        Check.pass("profiles", summary: summary)
      end

      def check_skills(skills)
        return errors << "skills must map role names to file path arrays" unless skills.is_a?(Hash)
        skills.each { |role, paths| check_group("skills.#{role}", paths: paths) }
      end

      def check_group(label, paths:)
        return errors << "#{label} must be an array of file paths" unless paths.is_a?(Array)
        paths.each { |raw| inspect_path(raw, label: label) }
      end

      def inspect_path(raw, label:)
        return errors << "#{label} contains a non-string path" unless raw.is_a?(String) && !raw.strip.empty?
        full = File.expand_path(raw, root)
        return errors << "#{label}: missing #{full}" unless File.file?(full)
        return errors << "#{label}: exceeds 64 KB (#{full})" if File.size(full) > Config::ProfileLoader::MAX_BYTES
        entries << full
      end
    end
  end
end
