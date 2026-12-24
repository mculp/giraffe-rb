# frozen_string_literal: true

require "fileutils"
require "rbconfig"
require "tmpdir"
require_relative "../../command"
require_relative "gh/cli"

module Giraffe
  module Eval
    module Lifecycle
      # One trial's directory: the repository that is pushed to, the clone the arm works in, and the simulated GitHub with
      # the gh command that talks to it. It is removed however the trial ends.
      Stage = Data.define(:root) do
        const_set(:REPO, "example/corner-shop")
        const_set(:IDENTITY, {"user.name" => "Shop Dev", "user.email" => "dev@corner-shop.invalid", "commit.gpgsign" => "false", "push.negotiate" => "false"}.freeze)

        def self.open(scenario)
          root = File.realpath(Dir.mktmpdir("giraffe-lifecycle-"))
          yield new(root: root).prepare(scenario)
        ensure
          discard(root) if root
        end

        # Writable first: a run can leave a directory read-only, which nothing could then empty.
        def self.discard(root)
          FileUtils.chmod_R("u+w", root, force: true)
          FileUtils.rm_rf(root)
        end

        def repo = File.join(root, "repo")
        def origin = File.join(root, "origin.git")
        def runs_dir = File.join(root, "runs")
        def github = File.join(root, "github")
        def bin = File.join(root, "bin")
        def state = Gh::State.new(File.join(github, "state.json"))
        def env = {"PATH" => "#{bin}:#{ENV.fetch('PATH')}"}
        def base = git("rev-parse", "origin/main").strip

        def prepare(scenario)
          FileUtils.cp_r(scenario.shop, repo)
          commit_shop
          push_shop
          open_github
          self
        end

        def git(*args) = Command.new.run!(["git", *args], cwd: repo)

        private

        def commit_shop
          git("init", "-q", "-b", "main")
          self.class::IDENTITY.each { |key, value| git("config", key, value) }
          git("add", "-A")
          git("commit", "-q", "-m", "Corner Shop 1.2.0")
        end

        def push_shop
          Command.new.run!(["git", "init", "-q", "--bare", "-b", "main", origin], cwd: root)
          git("remote", "add", "origin", origin)
          git("push", "-q", "-u", "origin", "main")
        end

        def open_github
          FileUtils.mkdir_p([github, bin])
          FileUtils.cp_r(File.expand_path("gh", __dir__), File.join(github, "gh"))
          Gh::State.create(File.join(github, "state.json"), repo: self.class::REPO, origin: origin)
          install_gh
        end

        def install_gh
          command("gh", ruby: <<~RUBY)
            require "#{github}/gh/cli"
            exit Giraffe::Eval::Lifecycle::Gh::Cli.call(ARGV, path: "#{github}/state.json")
          RUBY
        end

        # Puts a Ruby program on the trial's PATH.
        def command(name, ruby:)
          path = File.join(bin, name)
          File.write(path, "#!#{RbConfig.ruby}\n# frozen_string_literal: true\n\n#{ruby}")
          File.chmod(0o755, path)
          path
        end
      end
    end
  end
end
