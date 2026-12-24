# frozen_string_literal: true

require "open3"
require_relative "../config/repo_location"
require_relative "check"

module Giraffe
  class Doctor
    # Checks that the configured repository is a Git checkout and that runs_dir can be written.
    module PathChecks
      def self.repo(path, blocking: true)
        loc = Config::RepoLocation.resolve(path)
        return Check.pass("repo", summary: "Git repository is ready", detail: repo_detail(loc)) if File.directory?(path) && git_repo?(loc.git_root)
        detail = File.directory?(path) ? "#{path} is not a Git repository" : "#{path} does not exist"
        fix = "Set repo in config to an existing Git checkout"
        blocking ? Check.fail("repo", summary: "Repository path is not a valid Git repo", detail: detail, fix: fix) : Check.warn("repo", summary: "Current directory is not a Git repo", detail: detail, fix: fix)
      end

      def self.repo_detail(loc)
        loc.monorepo? ? "#{loc.repo} (git root: #{loc.git_root}, subdir: #{loc.repo_subdir})" : loc.repo
      end

      def self.git_repo?(path)
        return false unless File.directory?(path)
        File.exist?(File.join(path, ".git")) || git_rev_parse?(path)
      end

      def self.git_rev_parse?(path)
        Open3.capture3("git", "-C", path, "rev-parse", "--git-dir").last.success?
      rescue SystemCallError
        false
      end

      def self.runs_dir(path)
        return writable_dir_check(path) if File.exist?(path)
        parent = nearest_existing_parent(path)
        return Check.pass("runs_dir", summary: "runs_dir parent is writable", detail: "#{path} (parent: #{parent})") if parent && File.writable?(parent)
        Check.fail("runs_dir", summary: "runs_dir cannot be created", detail: "#{path} has no writable parent directory", fix: "Choose a writable runs_dir path")
      end

      def self.writable_dir_check(path)
        return Check.pass("runs_dir", summary: "runs_dir exists and is writable", detail: path) if File.directory?(path) && File.writable?(path)
        Check.fail("runs_dir", summary: "runs_dir is not a writable directory", detail: path, fix: "Ensure #{path} is a writable directory")
      end

      def self.nearest_existing_parent(path)
        current = File.dirname(path)
        current = File.dirname(current) until File.exist?(current) || current == File.dirname(current)
        File.directory?(current) ? current : nil
      end
      private_class_method :repo_detail, :git_repo?, :git_rev_parse?, :writable_dir_check, :nearest_existing_parent
    end
  end
end
