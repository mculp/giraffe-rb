# frozen_string_literal: true

require "fileutils"
require "open3"
require "tmpdir"

module CoreTestProject
  ROOT = File.expand_path("../..", __dir__)
  WRAPPED = {
    "tests/wrapped_test.sh" => "#!/usr/bin/env bash\nruby tests/wrapped_test.rb\nruby tests/inner_test.rb\n",
    "tests/wrapped_test.rb" => "puts 'RAN_WRAPPED'\n",
    "tests/inner_test.rb" => "puts 'RAN_INNER'\n"
  }.freeze
  OBSERVER = {
    "tests/observer_test.sh" => "#!/usr/bin/env bash\nruby tests/observer_artifact_test.rb\n",
    "tests/observer_artifact_test.rb" => "puts 'RAN_OBSERVER'\n"
  }.freeze

  private

  def scratch(orphan:, jobs: nil, env: {}, **fixtures)
    Dir.mktmpdir("gir81") do |directory|
      prepare(directory, files: suite_files(orphan: orphan, **fixtures))
      Open3.capture2e(env.merge(jobs ? {"GIRAFFE_TEST_JOBS" => jobs} : {}), "bash", "bin/test", chdir: directory)
    end
  end

  def suite_files(orphan:, wrapped: true, observer: false, extra: {})
    files = extra.dup
    files["tests/orphan_test.rb"] = orphan if orphan
    files.merge!(WRAPPED) if wrapped
    files.merge!(OBSERVER) if observer
    files
  end

  def prepare(directory, files:)
    FileUtils.mkdir_p(%w[bin tests evals/build].map { |sub| File.join(directory, sub) })
    files.each { |path, body| write_fixture(directory, path: path, body: body) }
    FileUtils.cp(File.join(ROOT, "bin/test"), File.join(directory, "bin/test"))
    %w[evals/grade_test.py evals/build/grade_test.py].each { |py| File.write(File.join(directory, py), "print('ok')\n") }
  end

  def write_fixture(directory, path:, body:)
    file = File.join(directory, path)
    FileUtils.mkdir_p(File.dirname(file))
    File.write(file, body)
  end
end
