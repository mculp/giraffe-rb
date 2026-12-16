# frozen_string_literal: true

module HarnessRepositoryFixture
  include HarnessConstants
  include HarnessDoubles

  # Sandboxes don't nest: inside one, applying another fails, and so do the tests that need the real thing. Where
  # there is no sandbox-exec at all, nothing is skipped here.
  private def skip_inside_a_sandbox
    _out, status = Open3.capture2e("sandbox-exec", "-p", "(version 1)(allow default)", "/usr/bin/true")
    skip "already inside a sandbox, which cannot be nested" unless status.success?
  rescue Errno::ENOENT
    nil
  end

  def setup
    repository_prepare_fixture
    repository_write_fixture
    repository_commit_fixture
    write_fixture_for_setup
    @github = FakeGitHub.new
  end

  private def repository_prepare_fixture
    skip_inside_a_sandbox if NEEDS_A_SANDBOX_OF_THEIR_OWN.include?(name)
    @tmp = Dir.mktmpdir("giraffe-harness-test-")
    @repo = File.join(tmp, "app")
    @git = Giraffe::Git.new
    @command = Giraffe::Command.new
  end

  private def repository_write_fixture
    Dir.mkdir(repo)
    git.call(repo, "init", "-b", "main")
    git.call(repo, "config", "user.name", "Giraffe Test")
    git.call(repo, "config", "user.email", "giraffe@example.test")
    File.write(File.join(repo, "app.rb"), "puts 'base'\n")
  end

  private def repository_commit_fixture
    git.commit(repo, message: "base")
    @origin = File.join(tmp, "origin.git")
    command.run!(["git", "init", "--bare", origin], cwd: tmp)
    git.call(repo, "remote", "add", "origin", origin)
    git.call(repo, "push", "-u", "origin", "main")
  end

  private def write_fixture_for_setup
    @old_env = ENV.to_h
    ENV["FAKE_TEMPER_CONTEXT"] = File.join(tmp, "temper.json")
    ENV["FAKE_TEMPER_LOG"] = File.join(tmp, "temper.log")
    ENV["PR_GRAPH_TEMPER_BIN"] = File.join(ROOT, "evals/fixtures/fake_temper.rb")
    File.write(ENV["FAKE_TEMPER_CONTEXT"], JSON.generate("context" => "+test/runs", "rows" => [], "contents" => {}, "artifacts" => [], "shapes" => {}))
  end

  def teardown
    return unless tmp # setup skipped before it made anything

    ENV.replace(old_env)
    FileUtils.remove_entry(tmp)
  end

  private def install_hook(body, name: "post-checkout")
    hook = File.join(repo, ".git/hooks", name)
    File.write(hook, "#!/bin/sh\n#{body}\n")
    File.chmod(0o755, hook)
    git.call(repo, "config", "--local", "core.hooksPath", File.dirname(hook))
  end

  private def commit_base(message)
    git.commit(repo, message: message)
    git.call(repo, "push", "origin", "main")
  end

  private

  attr_reader :command, :github, :git, :old_env, :origin, :remote_backend, :remote_waits, :repo, :runner, :tmp
end
