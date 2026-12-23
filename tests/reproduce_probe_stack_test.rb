# frozen_string_literal: true

require_relative "support/harness_fixture"

# Which language REPRODUCE asks for and runs, from what a repository configures and holds.
class ReproduceProbeStackTest < Minitest::Test
  Stack = Giraffe::Steps::Reproduce::ProbeStack

  COMMANDS = {
    ["node", "--test", "{spec}"] => Stack::NODE,
    ["/usr/local/bin/node", "--test", "{spec}"] => Stack::NODE,
    ["npx", "vitest", "run", "{spec}"] => Stack::NODE,
    ["mise", "exec", "node@22", "--", "npm", "test"] => Stack::NODE,
    ["sh", "-c", "cd panel && node --test {spec}"] => Stack::NODE,
    ["python3.12", "-m", "pytest", "{spec}"] => Stack::PYTHON,
    ["uv", "run", "pytest", "{spec}"] => Stack::PYTHON,
    ["env", "NODE=/opt/node", "bundle", "exec", "rspec", "{spec}:{line}"] => Stack::RUBY,
    ["ruby", "scripts/run_minitest.rb", "{spec}:{line}"] => Stack::RUBY,
    ["./scripts/test.py", "{spec}"] => Stack::PYTHON
  }.freeze

  def test_the_spec_command_decides_whatever_the_manifests_say
    in_repo("Gemfile", "package.json", "pyproject.toml") do |dir|
      COMMANDS.each { |argv, stack| assert_equal stack, Stack.resolve(dir, config: {"spec_command" => argv}), argv.inspect }
    end
  end

  MANIFESTS = {
    ["orca-plugin.json"] => Stack::NODE, ["package.json"] => Stack::NODE, ["pyproject.toml"] => Stack::PYTHON,
    ["requirements.txt"] => Stack::PYTHON, ["Gemfile"] => Stack::RUBY, ["thing.gemspec"] => Stack::RUBY,
    ["Gemfile", "package.json"] => Stack::RUBY, ["package.json", "requirements.txt"] => Stack::NODE, [] => Stack::RUBY
  }.freeze

  def test_manifests_decide_when_no_command_names_a_language
    MANIFESTS.each do |files, stack|
      in_repo(*files) { |dir| assert_equal stack, Stack.resolve(dir, config: {"spec_command" => ["bin/test", "{spec}"], "checks" => []}), files.inspect }
    end
  end

  def test_checks_that_agree_decide_when_manifests_do_not
    in_repo { |dir| assert_equal Stack::NODE, Stack.resolve(dir, config: {"checks" => [%w[bin/lint], %w[node --test]]}) }
    in_repo("Gemfile", "package.json") { |dir| assert_equal Stack::NODE, Stack.resolve(dir, config: {"checks" => [%w[npm test]]}) }
  end

  def test_checks_that_disagree_or_contradict_the_only_manifest_do_not_decide
    in_repo("Gemfile", "package.json") { |dir| assert_equal Stack::RUBY, Stack.resolve(dir, config: {"checks" => [%w[npm test], %w[bundle exec rspec]]}) }
    in_repo("package.json") { |dir| assert_equal Stack::NODE, Stack.resolve(dir, config: {"checks" => [%w[ruby lint.rb]]}) }
  end

  def test_python_runs_in_the_checkouts_own_virtual_environment_when_it_has_one
    in_repo { |dir| assert_equal "python3", Stack::PYTHON.program_in(dir) }
    in_repo(".venv/bin/python3") do |dir|
      assert_equal [File.join(dir, ".venv/bin/python3"), "node"], [Stack::PYTHON.program_in(dir), Stack::NODE.program_in(dir)]
    end
  end

  def test_a_command_with_an_unclosed_quote_is_still_read
    in_repo { |dir| assert_equal Stack::NODE, Stack.resolve(dir, config: {"spec_command" => ["sh", "-c", "node it's"]}) }
  end

  private

  def in_repo(*files)
    Dir.mktmpdir do |dir|
      files.map { |file| File.join(dir, file) }.each { |path| FileUtils.mkdir_p(File.dirname(path)) && FileUtils.touch(path) }
      yield dir
    end
  end
end

# The real interpreters run real probes in a real checkout.
class ReproduceProbeLanguageE2eTest < Minitest::Test
  include HarnessFixture
  extend HarnessSharding

  PROBES = {
    "probe.mjs" => [["node", "--test", "{spec}"], "import fs from 'node:fs'\nif (fs.readFileSync('app.rb', 'utf8').includes('hello')) { console.log('wrong greeting'); process.exit(1) }\n", "node stored-probe.mjs"],
    "probe.py" => [["python3", "-m", "pytest", "{spec}"], "import sys\nif 'hello' in open('app.rb').read():\n    print('wrong greeting')\n    sys.exit(1)\n", "python3 stored-probe.py"],
    "probe.rb" => [[RbConfig.ruby, "{spec}"], "if File.read('app.rb').include?('hello')\n  puts 'wrong greeting'\n  exit 1\nend\n", "ruby stored-probe.rb"]
  }.freeze

  PROBES.each do |file, (spec_command, source, label)|
    define_method("test_#{file.tr('.', '_')}_is_asked_for_and_run") do
      run = reproduce([source], spec_command: spec_command)
      assert_equal file, inputs_of_calls_to("reproduce").first.dig("probe", "file")
      assert_equal [file], Dir.children(File.join(run.directory, "probe"))
      assert_equal [label, "wrong greeting\n"], kept_artifact(run, family: "repro_report")["evidence"].first.values_at("command", "excerpt")
    end
  end

  def test_a_probe_in_another_language_is_refused_by_name_and_asked_for_again
    node, ruby = PROBES.fetch("probe.mjs")[1], PROBES.fetch("probe.rb")[1]
    run = reproduce([node, ruby], spec_command: [RbConfig.ruby, "{spec}"])
    assert_equal 2, calls_to("reproduce").length
    assert_match(/the probe must be Ruby source, because the harness runs it as `ruby stored-probe\.rb`; its syntax check failed/, refusal_shown)
    assert_equal "reproduced", kept_artifact(run, family: "repro_report")["status"]
  end

  # Ruby quotes the bad line and exits 1, which is all this probe claims it will show.
  def test_a_syntax_error_that_quotes_the_expected_output_is_no_reproduction
    source = "const broken = 'wrong greeting' {\n"
    error = assert_raises(Giraffe::InvalidOutput) { reproduce([source, source], spec_command: [RbConfig.ruby, "{spec}"]) }
    assert_match(/its syntax check failed/, error.message)
  end

  private

  def reproduce(sources, spec_command:)
    data = bug_script
    data["reproduce"] = sources.map { |source| data["reproduce"][0].merge("source" => source, "expected_exit" => 1, "expected_output" => "wrong greeting") }
    data["plan"] = [{"questions" => ["Stop here?"]}]
    start(spec_command: spec_command).tap { |run| execute(run, data: data) }
  end

  def refusal_shown = JSON.parse(calls_to("reproduce").last[:prompt].lines.last).fetch("previous_output_refused_because")
end
