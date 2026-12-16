# frozen_string_literal: true

require "json"

module Giraffe
  class Observer
    # Reads the completion record a delivered run writes beside its journal.
    module Completion
      FILE = "completion.json"

      def self.read(run)
        path = File.join(run.directory, FILE)
        return {} unless readable?(path)
        data = parse(path)
        data.is_a?(Hash) ? {"completion" => data} : {}
      end

      def self.readable?(path) = File.file?(path) && !File.symlink?(path)

      def self.parse(path)
        JSON.parse(File.read(path))
      rescue JSON::ParserError, SystemCallError
        nil
      end
    end
  end
end
