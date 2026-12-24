# frozen_string_literal: true

require_relative "../workflows/directory_loader"
require_relative "../workflows/library"
require_relative "check"

module Giraffe
  class Doctor
    # Verifies file-backed workflow templates load and compile cleanly against the repository config.
    class WorkflowChecks
      def self.call(config) = new(config).call

      def initialize(config) = @config = config

      def call
        files = Workflows::DirectoryLoader.load(config.workflow_dirs)
        Workflows::Library.new(config).index
        Check.pass("workflows", summary: files.empty? ? "No file-backed workflows configured" : "All #{files.size} workflow file(s) are valid")
      rescue Error, Workflows::Invalid => error
        Check.fail("workflows", summary: "Workflow validation failed", detail: error.message, fix: "Fix invalid workflow files in workflows/")
      end

      private

      attr_reader :config
    end
  end
end
