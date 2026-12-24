# frozen_string_literal: true

require_relative "check"
require_relative "hooks_path_advisory"
require_relative "inside_path"
require_relative "sandbox_advisories"

module Giraffe
  class Doctor
    # Non-blocking Shift-Left warnings. A clean repository yields no rows at all.
    class AdvisoryChecks
      def initialize(data, home:)
        @data, @home = data, home
      end

      def call = runs_dir_advisories + sandbox_advisories

      private

      attr_reader :data, :home

      def sandbox_advisories
        return [] unless data["sandbox_checks"]
        SandboxAdvisories.new(data).call + HooksPathAdvisory.new(data, home: home).call
      end

      def runs_dir_advisories
        return [] unless in_plugin_tree?
        [Check.warn("orca_runs_dir", summary: "runs_dir is inside an Orca plugin checkout",
                                     detail: "Orca dev-plugin watchers can hot-reload mid-run, and `orca plugin inspect` has a 50 MB ceiling",
                                     fix: "Move runs_dir out of the repository, e.g. a sibling .giraffe-runs/<slug> directory")]
      end

      # Looks for a manifest in every directory from runs_dir up to the Git root, so nested plugins count.
      def in_plugin_tree?
        runs_dir, root = data.values_at("runs_dir", "git_root")
        InsidePath.call(runs_dir, root: root) && manifest_between?(InsidePath.resolve(runs_dir), top: InsidePath.resolve(root))
      end

      def manifest_between?(dir, top:)
        return true if File.file?(File.join(dir, "orca-plugin.json"))
        dir != top && manifest_between?(File.dirname(dir), top: top)
      end
    end
  end
end
