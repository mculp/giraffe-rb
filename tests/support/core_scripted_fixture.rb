# frozen_string_literal: true

module CoreScriptedFixture
  # The runner works in a directory of its own inside another, so that a write which escapes lands somewhere the test cleans up.
  private attr_reader :parent, :tmp

  def setup
    @parent = Dir.mktmpdir("giraffe-scripted-test-")
    @tmp = File.join(parent, "work")
    Dir.mkdir(tmp)
  end

  def teardown = FileUtils.remove_entry(parent)

  # Hands a runner a request the way Model does, filling in what a test does not care about.
  def ask(runner, **request) = runner.call(Giraffe::Runners::Task.new(**{step: "build", prompt: "p", schema: {}, cwd: tmp, writable: false, budget_usd: 1.0}.merge(request)))
  private

  def script(*entries) = Giraffe::Runners::Scripted.new({"build" => entries})
end
