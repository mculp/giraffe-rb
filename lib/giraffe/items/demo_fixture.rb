# frozen_string_literal: true

require "fileutils"
require "json"
require "rbconfig"
require_relative "../git"
require_relative "../command"
require_relative "demo_script"

module Giraffe
  module Items
    # Materializes a self-contained local git repo, checks, lint, script, config, and bare-repo gh shim for the demo.
    class DemoFixture
      def initialize(root)
        @root = File.expand_path(root)
        @git, @command = Git.new, Command.new
      end

      def build
        FileUtils.mkdir_p(root)
        setup_repo
        write_support_files
        {"root" => root, "repo" => repo_dir, "runs_dir" => File.join(root, "runs"), "config_path" => File.join(root, "giraffe.json"),
         "ticket_path" => File.join(root, "ticket.json"), "gh_bin_dir" => File.join(root, "bin")}
      end

      private

      attr_reader :root, :git, :command

      def repo_dir = File.join(root, "repo")
      def origin_dir = File.join(root, "origin.git")

      def setup_repo
        init_git_repo
        write_repo_files
        git.commit(repo_dir, message: "Initial base app")
        init_bare_origin
      end

      def init_git_repo
        FileUtils.mkdir_p(File.join(repo_dir, "bin"))
        git.call(repo_dir, "init", "-b", "main")
        git.call(repo_dir, "config", "user.name", "Giraffe Demo")
        git.call(repo_dir, "config", "user.email", "demo@giraffe.test")
      end

      def write_repo_files
        File.write(File.join(repo_dir, "app.rb"), "puts 'base'\n")
        File.write(File.join(repo_dir, "bin/check_greeting.rb"), "abort 'missing greeting' unless File.read('app.rb').include?('greeting')\n")
        File.write(File.join(repo_dir, "bin/lint_greeting.rb"), "abort 'lint: greeting must include please' unless File.read('app.rb').include?('please')\n")
      end

      def init_bare_origin
        command.run!(["git", "init", "--bare", origin_dir], cwd: root)
        git.call(repo_dir, "remote", "add", "origin", origin_dir)
        git.call(repo_dir, "push", "-u", "origin", "main")
      end

      def write_support_files
        write_json("giraffe.json", payload: giraffe_config)
        write_json("script.json", payload: DemoScript.script)
        write_json("ticket.json", payload: DemoScript::TICKET)
        write_gh_shim
      end

      def write_json(name, payload:)
        File.write(File.join(root, name), JSON.pretty_generate(payload) + "\n")
      end

      def giraffe_config
        {"store" => "local", "repo" => repo_dir, "runs_dir" => File.join(root, "runs"), "github_repo" => "example/app",
         "base" => "origin/main", "pr_base" => "main", "runner" => "scripted", "script" => File.join(root, "script.json"),
         "sandbox_checks" => false, "checks" => [[RbConfig.ruby, "bin/check_greeting.rb"]],
         "lint" => [[RbConfig.ruby, "bin/lint_greeting.rb"]], "spec_command" => [RbConfig.ruby, "{spec}"],
         "workflow" => DemoScript.workflow}
      end

      def write_gh_shim
        dir = FileUtils.mkdir_p(File.join(root, "bin")).first
        path = File.join(dir, "gh")
        File.write(path, gh_shim_source(origin: origin_dir, state: File.join(root, "gh_head.txt")))
        File.chmod(0o755, path)
      end

      def gh_shim_source(origin:, state:)
        <<~RUBY
          #!#{RbConfig.ruby}
          require "json"
          require "open3"
          origin, state = #{origin.inspect}, #{state.inspect}
          if ARGV[0] == "pr" && ARGV[1] == "create"
            File.write(state, ARGV[ARGV.index("--head") + 1])
            puts "https://github.com/example/app/pull/12"
          elsif ARGV.last.end_with?("/pulls/12")
            branch = File.read(state).strip
            sha, = Open3.capture2("git", "-C", origin, "rev-parse", "refs/heads/\#{branch}")
            puts JSON.generate("node_id" => "PR_demo_12", "number" => 12, "html_url" => "https://github.com/example/app/pull/12",
                               "base" => {"ref" => "main"}, "head" => {"ref" => branch, "sha" => sha.strip},
                               "draft" => true, "state" => "open", "updated_at" => "2026-12-16T12:00:00Z")
          elsif ARGV.last.include?("/pulls?")
            puts "[[]]"
          else
            puts JSON.generate("node_id" => "R_demo", "full_name" => "example/app")
          end
        RUBY
      end
    end
  end
end
