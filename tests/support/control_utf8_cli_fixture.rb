# frozen_string_literal: true

module ControlUtf8CliFixture
  BIN = File.expand_path("../../bin/giraffe", __dir__)
  C_LOCALE = {"LC_ALL" => "C", "LANG" => "C", "LC_CTYPE" => "C"}.freeze
  UNSET_LOCALE = {"LC_ALL" => nil, "LANG" => nil, "LC_CTYPE" => nil}.freeze

  def setup
    @dir = Dir.mktmpdir
    @repo = File.join(dir, "repo")
    init_repo(repo)
    @config_path = File.join(dir, "giraffe.json")
    File.write(config_path, JSON.pretty_generate(config), encoding: Encoding::UTF_8)
  end

  private def config
    {"repo" => repo, "runs_dir" => File.join(dir, "runs"), "github_repo" => "example/app",
     "base" => "HEAD", "pr_base" => "main", "runner" => "scripted", "store" => "local",
     "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"], "profiles" => {},
     "workflow" => {"nodes" => [question_node("w-qa")]}}
  end

  private def question_node(id)
    {"id" => id, "kind" => "question", "name" => "Sign off — QA", "before" => "PUBLISH", "after" => [], "prompt" => "Approve café?"}
  end

  def teardown
    FileUtils.remove_entry(dir)
  end

  private

  private def run_cli(env, *args, stdin: nil)
    out, err, status = Open3.capture3(env, RbConfig.ruby, BIN, *args, stdin_data: stdin, binmode: true)
    [out.force_encoding(Encoding::UTF_8), err.force_encoding(Encoding::UTF_8), status]
  end

  private def init_repo(path)
    FileUtils.mkdir_p(path)
    system("git", "-C", path, "init", "-q", exception: true)
    configure_author(path)
    commit_readme(path)
  end

  private def commit_readme(path)
    File.write(File.join(path, "README.md"), "hello\n")
    system("git", "-C", path, "add", "README.md", exception: true)
    system("git", "-C", path, "commit", "-q", "-m", "init", exception: true)
  end

  private def configure_author(path)
    system("git", "-C", path, "config", "user.email", "test@example.com", exception: true)
    system("git", "-C", path, "config", "user.name", "Test", exception: true)
  end

  attr_reader :config_path, :dir, :repo
end
