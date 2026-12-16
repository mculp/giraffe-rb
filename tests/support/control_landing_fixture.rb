# frozen_string_literal: true

module ControlLandingFixture
  def setup
    @tmp = Dir.mktmpdir("giraffe-landing-test-")
    initialize_origin
    @work = clone("work")
    create_base
    @landing = Giraffe::Landing.new
  end

  private def initialize_origin
    @origin = File.join(tmp, "origin.git")
    sh(tmp, "git", "init", "-q", "--bare", "-b", "main", origin)
  end

  private def create_base
    commit(work, file: "README.md", text: "one\n", message: "start")
    sh(work, "git", "push", "-q", "origin", "HEAD:main")
  end


  def teardown = FileUtils.rm_rf(tmp)

  private def sh(dir, *argv)
    out, status = Open3.capture2e({"GIT_AUTHOR_NAME" => "t", "GIT_AUTHOR_EMAIL" => "t@t", "GIT_COMMITTER_NAME" => "t", "GIT_COMMITTER_EMAIL" => "t@t"}, *argv, chdir: dir)
    raise "#{argv.join(' ')}: #{out}" unless status.success?
    out.strip
  end

  private def clone(name)
    path = File.join(tmp, name)
    sh(tmp, "git", "clone", "-q", origin, path)
    sh(path, "git", "checkout", "-q", "-B", "main")
    # A real checkout has an identity; a CI runner has none to inherit, and a rebase writes commits.
    configure_author(path)
    path
  end

  private def configure_author(path)
    sh(path, "git", "config", "user.name", "t")
    sh(path, "git", "config", "user.email", "t@t")
  end

  private def commit(dir, file:, text:, message:)
    File.write(File.join(dir, file), text)
    sh(dir, "git", "add", file)
    sh(dir, "git", "commit", "-q", "-m", message)
    sh(dir, "git", "rev-parse", "HEAD")
  end

  private def origin_main = sh(tmp, "git", "--git-dir", origin, "rev-parse", "main")

  private

  attr_reader :landing, :origin, :tmp, :work
end
