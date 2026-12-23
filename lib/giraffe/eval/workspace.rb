# frozen_string_literal: true

require "fileutils"
require "tmpdir"

module Giraffe
  module Eval
    # One trial's temporary directory: the pinned checkout and the runs made from it. Removed however it ends.
    Workspace = Data.define(:root, :repo, :runs_dir) do
      def self.open(source, sha:)
        root = File.realpath(Dir.mktmpdir("giraffe-eval-"))
        yield prepare(source, sha: sha, root: root)
      ensure
        discard(root) if root
      end

      def self.prepare(source, sha:, root:)
        workspace = new(root: root, repo: File.join(root, "repo"), runs_dir: File.join(root, "runs"))
        source.checkout(sha, directory: workspace.repo)
        workspace
      end

      # Writable first: a run can leave a directory read-only, which nothing could then empty.
      def self.discard(root)
        FileUtils.chmod_R("u+w", root, force: true)
        FileUtils.rm_rf(root)
      end
    end
  end
end
