# frozen_string_literal: true

module Giraffe
  module Eval
    # Detects shell-based file edits and normalizes paths relative to a trial repository.
    module ShellEditDetector
      PATTERN = /\b(?:sed\s+-i|perl\s+-p?i|git\s+apply|patch\s+-|tee\s+|File\.write|File\.binwrite|IO\.write)\b|>{1,2}\s*(?:\.\/)?(?:lib|scripts|bin|tests)\//
      FILE_REF = %r{(?:\./)?(?:lib|scripts|bin|tests)/[A-Za-z0-9_./-]+\.[a-z]+}

      def self.paths(command)
        return [] unless PATTERN.match?(command.to_s)
        found = command.to_s.scan(FILE_REF).map { |path| path.delete_prefix("./") }.uniq
        found.empty? ? ["lib/unknown"] : found
      end

      def self.relative(path, repo_dir:)
        text = path.to_s
        return text unless repo_dir
        matched = prefixes(repo_dir).find { |prefix| text.start_with?("#{prefix}/") }
        matched ? text.delete_prefix("#{matched}/") : text
      end

      def self.prefixes(repo_dir)
        real = File.realpath(repo_dir)
        [repo_dir, real].uniq
      rescue SystemCallError
        [repo_dir]
      end
      private_class_method :prefixes
    end
  end
end
