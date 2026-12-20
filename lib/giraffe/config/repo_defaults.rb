# frozen_string_literal: true

require "open3"
require_relative "../../../scripts/pr_ci_contract"
require_relative "../init/stack_detector"
require_relative "repo_location"

module Giraffe
  class Config
    # Infers repository-local defaults (repo, runs_dir, store, github_repo, base, pr_base, commands)
    # when omitted from a minimal configuration file without overriding any explicit setting.
    class RepoDefaults
      GITHUB_REMOTE = %r{\A(?:https?://(?:[^/@]+@)?github\.com/|(?:ssh://)?git@github\.com[:/]|ssh://git@ssh\.github\.com:443/)([^/\s]+/[^/\s]+?)(?:\.git)?/?\z}i

      def self.apply(raw, root:) = new(raw, root: root).apply
      def self.inspect_repo(repo) = new({}, root: repo).repo_metadata(File.expand_path(repo))

      def initialize(raw, root:)
        @raw, @root = raw, File.expand_path(root)
      end

      def apply
        repo = resolve_repo
        inferred = base_defaults(repo).merge(command_defaults(repo))
        inferred.merge(raw)
      end

      def repo_metadata(repo)
        loc = RepoLocation.resolve(repo)
        base, pr_base = infer_bases(loc.git_root)
        {"github_repo" => infer_github_repo(loc.git_root), "base" => base, "pr_base" => pr_base,
         "git_root" => loc.git_root, "repo_subdir" => loc.repo_subdir}.compact
      end

      private

      attr_reader :raw, :root

      def resolve_repo
        in_dotdir = File.basename(root) == ".giraffe"
        value = raw["repo"]
        File.expand_path(value.nil? ? (in_dotdir ? ".." : ".") : value, root)
      end

      def base_defaults(repo)
        meta = repo_metadata(repo)
        {"repo" => repo, "runs_dir" => default_runs_dir, "store" => "local",
         "github_repo" => meta["github_repo"], "base" => meta["base"], "pr_base" => meta["pr_base"]}
      end

      def default_runs_dir
        File.basename(root) == ".giraffe" ? File.join(root, "runs") : File.join(root, ".giraffe", "runs")
      end

      def command_defaults(repo)
        return {} if raw.key?("checks") && raw.key?("spec_command")
        detected = Init::StackDetector.detect_commands(repo)
        %w[checks spec_command].each_with_object({}) do |key, extra|
          extra[key] = detected[key] if !raw.key?(key) && Array(detected[key]).any?
        end
      end

      def infer_github_repo(repo)
        url = git_capture(repo, "remote", "get-url", "origin")
        name = url&.slice(GITHUB_REMOTE, 1)
        name&.match?(PrGraph::PrCiContract::REPOSITORY_NAME) ? name : nil
      end

      def infer_bases(repo)
        return ["main", "main"] unless File.directory?(repo)
        from_origin_head(repo) || from_remote_or_branch(repo)
      end

      def from_origin_head(repo)
        ref = git_capture(repo, "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD")
        return unless ref && !ref.empty?
        [ref, ref.sub(%r{\A[^/]+/}, "")]
      end

      def from_remote_or_branch(repo)
        branch = git_capture(repo, "symbolic-ref", "--quiet", "--short", "HEAD")
        return ["origin/#{branch}", branch] if branch && ref_exists?(repo, ref: "refs/remotes/origin/#{branch}")
        return %w[origin/main main] if ref_exists?(repo, ref: "refs/remotes/origin/main")
        return %w[origin/master master] if ref_exists?(repo, ref: "refs/remotes/origin/master")
        local_branch(repo, branch: branch)
      end

      def local_branch(repo, branch:)
        return [branch, branch] if branch
        found = %w[main master trunk].find { |name| ref_exists?(repo, ref: "refs/heads/#{name}") }
        found ? [found, found] : %w[main main]
      end

      def ref_exists?(repo, ref:)
        !git_capture(repo, "show-ref", "--verify", "--quiet", ref).nil?
      end

      def git_capture(repo, *args)
        return unless File.directory?(repo)
        out, _err, status = Open3.capture3("git", "-C", repo, *args)
        status.success? ? out.strip : nil
      rescue SystemCallError
        nil
      end
    end
  end
end
