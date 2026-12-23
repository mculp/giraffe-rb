# frozen_string_literal: true

module Giraffe
  module Eval
    # Tells the repository's source and test paths from every other path a command names.
    module RepoPaths
      ROOT = %r{\A(?:lib|scripts|bin|tests)(?:/|\z)}
      # A checkout named through a variable, a command or an interpolation: $ROOT/lib, $(pwd)/lib, {root}/lib, #{root}/lib.
      CHECKOUT = %r{\A(?:\$(?!TMP|HOME)\w+|\$?\#?\{(?!TMP|HOME)[^{}/]*\}|\$\([^()]*\))/}
      TOKEN = %r{(?:\$\([^()\s]*\)|[\w.~$\#{}@+*-])*(?:/[\w.$\#{}@+*-]+)+}

      module_function

      # The path as the repository names it, or nil when it is somewhere else.
      def locate(word)
        path = word.to_s.sub(CHECKOUT, "").sub(%r{\A(?:\./)+}, "")
        path if ROOT.match?(path)
      end

      def scan(text) = text.to_s.scan(TOKEN).filter_map { |token| locate(token.sub(/\.\z/, "")) }.uniq

      # A command with the checkout's own absolute path taken off every file it names.
      def localize(command, repo_dir:)
        prefixes(repo_dir).reduce(command.to_s) { |text, prefix| text.gsub(%r{(?<![\w./-])#{Regexp.escape(prefix)}/(?=\w)}, "") }
      end

      def relative(path, repo_dir:)
        text = path.to_s
        matched = prefixes(repo_dir).find { |prefix| text.start_with?("#{prefix}/") }
        matched ? text.delete_prefix("#{matched}/") : text
      end

      # macOS names its temporary directories with and without /private.
      def prefixes(repo_dir)
        return [] if repo_dir.to_s.empty?
        [repo_dir, real(repo_dir)].flat_map { |dir| [dir, dir.delete_prefix("/private")] }.uniq
      end

      def real(directory)
        File.realpath(directory)
      rescue SystemCallError
        directory
      end
    end
  end
end
