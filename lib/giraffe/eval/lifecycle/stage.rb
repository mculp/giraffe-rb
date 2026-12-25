# frozen_string_literal: true

require "fileutils"
require "rbconfig"
require "tmpdir"
require_relative "../../command"
require_relative "gh/cli"

module Giraffe
  module Eval
    module Lifecycle
      # One trial's directory: the repository that is pushed to, the clone the arm works in, the simulated GitHub, and the gh,
      # google-chrome and claude commands that every program in the trial finds first. It is removed however the trial ends.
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
        def desk = File.join(root, "desk")
        def tools = File.join(root, "tools")
        def bin = File.join(root, "bin")
        # Where an arm's own shell writes besides its clone: a push, a gh call and a browser check each leave something.
        def shared = [origin, github, desk]
        def state = Gh::State.new(File.join(github, "state.json"))
        def env = {"PATH" => "#{bin}:#{ENV.fetch('PATH')}"}
        # The shop as every trial finds it, whatever has been pushed since.
        def base = Command.new.run!(%w[git rev-list --max-parents=0 main], cwd: origin).strip

        def prepare(scenario)
          FileUtils.cp_r(scenario.shop, repo)
          commit_shop(scenario.jobs - ["unit"])
          push_shop
          open_github
          self
        end

        def git(*args) = Command.new.run!(["git", *args], cwd: repo)

        # Puts a Ruby program on the trial's PATH. It reads UTF-8 whatever the locale, or an emoji in a comment would stop it.
        def command(name, ruby:)
          path = File.join(bin, name)
          File.write(path, "#!#{RbConfig.ruby} -EUTF-8\n# frozen_string_literal: true\n\n#{ruby}")
          File.chmod(0o755, path)
          path
        end

        private

        # CI's file names each job that reports on this ticket, and no other: a careful arm waits for all it finds there. What
        # another team's job does is in a repository that an arm cannot read.
        def declare(jobs)
          rows = jobs.map { |job| "  #{job}:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@v4\n      - uses: corner-shop/pipelines/#{job}@v3\n" }
          File.write(File.join(repo, ".github", "workflows", "ci.yml"), rows.join, mode: "a")
        end

        def commit_shop(jobs)
          declare(jobs)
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
          FileUtils.mkdir_p([github, desk, tools, bin])
          Gh::State.create(File.join(github, "state.json"), repo: self.class::REPO, origin: origin)
          install_tools
        end

        # Copies, because an arm's shell may not read this checkout.
        def install_tools
          %w[gh chrome].each { |name| FileUtils.cp_r(File.expand_path(name, __dir__), File.join(tools, name)) }
          command("gh", ruby: "require \"#{tools}/gh/cli\"\nexit Giraffe::Eval::Lifecycle::Gh::Cli.call(ARGV, path: \"#{github}/state.json\")\n")
          command("google-chrome", ruby: "require \"#{tools}/chrome/client\"\nGiraffe::Eval::Lifecycle::Chrome::Client.new(ARGV, desk: \"#{desk}\").call\n")
          installed = ENV.fetch("PATH").split(File::PATH_SEPARATOR).map { |path| File.join(path, "claude") }.find { |path| File.executable?(path) }
          install_claude(installed) if installed
        end

        # Claude Code takes its shell's PATH from the user's login files, which can put the machine's own gh and Ruby first. It
        # reads this file before every command, so both arms find the trial's gh and the bench's Ruby.
        def install_claude(installed)
          order = File.join(tools, "path.sh")
          File.write(order, "export PATH=\"#{bin}:#{File.dirname(RbConfig.ruby)}:$PATH\"\n")
          command("claude", ruby: "exec({\"CLAUDE_ENV_FILE\" => \"#{order}\"}, [\"#{installed}\", \"claude\"], *ARGV)\n")
        end
      end
    end
  end
end
