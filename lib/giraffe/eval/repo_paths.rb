# frozen_string_literal: true

module Giraffe
  module Eval
    # Tells the repository's source and test paths from every other path a command names.
    module RepoPaths
      ROOT = %r{\A(?:lib|scripts|bin|tests)(?:/|\z)}
      # A checkout named through a variable, a command or an interpolation: $ROOT/lib, $(pwd)/lib, {root}/lib, #{root}/lib.
      CHECKOUT = %r{\A(?:\$(?!TMP|HOME)\w+|\$?\#?\{(?!TMP|HOME)[^{}/]*\}|\$\([^()]*\))/}
      ELSEWHERE = /\A(?:[\/~]|\$\{?(?:TMP|HOME)|\$\(mktemp)/
      # Names that say they are the checkout, which holds from anywhere: $OLDPWD, $ROOT, {repo_root}.
      NAMED = %r{\A[$\#\{]+(?:(?:OLD)?PWD|(?:REPO|CHECKOUT)(?:_?(?:ROOT|DIR|PATH))?|ROOT(?:_?DIR)?)\}?/}i
      FILE = %r{\A[\w.@+/-]*[\w-]\.\w+\z}
      TOKEN = %r{(?:\$\([^()\s]*\)|[\w.~$\#{}@+*-])*(?:/[\w.$\#{}@+*-]+)+}

      module_function

      # The path as the repository names it, or nil when it is somewhere else.
      def locate(word)
        path = word.to_s.sub(CHECKOUT, "").sub(%r{\A(?:\./)+}, "")
        path if ROOT.match?(path)
      end

      # The path +word+ names from +directory+: nil for the checkout's root, "" for a directory outside it, where only a
      # path NAMED for the checkout is the repository. Below the root, only what looks like a file is taken for one.
      def from(directory, word:)
        return locate(word) if directory.nil? || word.match?(NAMED)
        return if directory.empty?
        return locate(word) if CHECKOUT.match?(word)
        locate(File.expand_path(word, "/#{directory}").delete_prefix("/")) if word.match?(FILE)
      end

      # Where a cd leads.
      def enter(directory, word:)
        return "" if word.match?(ELSEWHERE)
        return locate(word) if word.start_with?("$")
        return if word == "-"
        directory == "" ? "" : File.expand_path(word, "/#{directory}").delete_prefix("/").then { |path| path unless path.empty? }
      end

      def scan(text) = text.to_s.scan(TOKEN).filter_map { |token| locate(token.sub(/\.\z/, "")) }.uniq

      # A command with the checkout's own absolute path written as $PWD, so that it means the same after a cd.
      def localize(command, repo_dir:)
        prefixes(repo_dir).reduce(command.to_s) { |text, prefix| text.gsub(%r{(?<![\w./-])#{Regexp.escape(prefix)}(?![\w.-])}) { "$PWD" } }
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
