# frozen_string_literal: true

require "fileutils"
require "tmpdir"

module Giraffe
  module Eval
    # One trial's temporary directory: the pinned checkout and the runs made from it. Removed however it ends.
    Workspace = Data.define(:root, :repo, :runs_dir) do
      # Kept beside the checkout, so no command a model reads names where the solution's repository is.
      const_set(:STYLE_SCRIPT, File.expand_path("changed_style.rb", __dir__))

      def self.open(source, sha:)
        root = File.realpath(Dir.mktmpdir("giraffe-eval-"))
        yield prepare(source, sha: sha, root: root)
      ensure
        discard(root) if root
      end

      def self.prepare(source, sha:, root:)
        workspace = new(root: root, repo: File.join(root, "repo"), runs_dir: File.join(root, "runs"))
        source.checkout(sha, directory: workspace.repo)
        FileUtils.cp(self::STYLE_SCRIPT, workspace.style_script)
        workspace
      end

      # Writable first: a run can leave a directory read-only, which nothing could then empty.
      def self.discard(root)
        FileUtils.chmod_R("u+w", root, force: true)
        FileUtils.rm_rf(root)
      end

      def style_script = File.join(root, "changed_style.rb")
    end
  end
end
