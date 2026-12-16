# frozen_string_literal: true

module CoreGitRepository
  # Runs every command for real and remembers it. A reply the test supplies stands in for running that argv.
  private attr_reader :git, :old_env, :repo, :scratch, :tmp

  class RecordingCommand
    private attr_reader :replies

    attr_reader :calls

    def initialize(replies = {}, command: Giraffe::Command.new)
      @replies, @calls, @command = replies, [], command
    end

    def capture(argv, **options)
      calls << [argv, options]
      reply = replies[argv]
      reply ? reply.call : command.capture(argv, **options)
    end

    def run!(argv, **options)
      result = capture(argv, **options)
      raise Giraffe::Error, "#{argv.first} failed (#{result['status']}): #{Giraffe::Command.tail(result['stderr'])}" unless result["status"].zero?
      result.fetch("stdout")
    end

    def checkouts = calls.select { |argv, _| argv.first(3) == %w[git worktree add] }
    def removals = calls.select { |argv, _| argv.first(3) == %w[git worktree remove] }

    private attr_reader :command
  end

  def setup
    @old_env = ENV.to_h
    @tmp = File.realpath(Dir.mktmpdir("giraffe-git-test-"))
    # Nobody's own git configuration reaches these repositories, and nothing a test makes escapes into the shared tmp.
    isolate_git_environment
    initialize_git
    make_repository
  end

  private def initialize_git
    @repo = File.join(tmp, "app")
    @git = Giraffe::Git.new
  end

  private def isolate_git_environment
    ENV["HOME"] = File.join(tmp, "home")
    ENV["XDG_CONFIG_HOME"] = File.join(tmp, "home/.config")
    ENV["GIT_CONFIG_NOSYSTEM"] = "1"
    ENV["TMPDIR"] = @scratch = File.join(tmp, "scratch")
    [ENV["HOME"], scratch].each { |directory| Dir.mkdir(directory) }
  end

  def teardown
    ENV.replace(old_env)
    FileUtils.chmod_R("u+w", tmp, force: true)
    FileUtils.remove_entry(tmp)
  end

  private

  def make_repository
    origin = File.join(tmp, "origin.git")
    create_initial_repository
    attach_repository_origin(origin: origin)
  end

  def create_initial_repository
    Dir.mkdir(repo)
    sh(repo, "init", "-q", "-b", "main")
    sh(repo, "config", "user.name", "Giraffe Test")
    sh(repo, "config", "user.email", "giraffe@example.test")
    write("app.rb", content: "puts 'base'\n")
  end

  def attach_repository_origin(origin:)
    commit_all("base")
    sh(tmp, "init", "-q", "--bare", origin)
    sh(repo, "remote", "add", "origin", origin)
    sh(repo, "push", "-q", "-u", "origin", "main")
  end

  def sh(directory, *args)
    out, err, status = Open3.capture3("git", *args, chdir: directory)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?
    out
  end

  def write(name, content:, directory: repo)
    FileUtils.mkdir_p(File.dirname(File.join(directory, name)))
    File.write(File.join(directory, name), content)
  end

  def commit_all(message, directory: repo)
    sh(directory, "add", "-A")
    sh(directory, "commit", "-q", "-m", message)
    sh(directory, "rev-parse", "HEAD").strip
  end

  def head(directory = repo) = sh(directory, "rev-parse", "HEAD").strip
  def head_of(ref) = sh(repo, "rev-parse", ref).strip
  def branch(directory = repo) = sh(directory, "branch", "--show-current").strip

  def install_hook(body, name: "post-checkout")
    hook = File.join(repo, ".git/hooks", name)
    File.write(hook, "#!/bin/sh\n#{body}\n")
    File.chmod(0o755, hook)
  end

  def registered_worktrees = sh(repo, "worktree", "list", "--porcelain").lines.grep(/\Aworktree /).map { |line| line.chomp.delete_prefix("worktree ") }

  def worktree(path: File.join(tmp, "tree"), branch: "run-a", base: "main", git: self.git)
    git.worktree(repo: repo, path: path, branch: branch, base: base)
  end

  # Status lists the path a rename or copy came from right after the path it went to.
  def assert_follows(paths, first:, second:)
    assert_equal second, paths[paths.index(first) + 1], "#{second} should follow #{first} in #{paths.inspect}"
  end
end
