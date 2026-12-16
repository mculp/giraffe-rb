# frozen_string_literal: true

module CoreCheckFixture
  private attr_reader :checks, :command, :tmp

  def setup
    @tmp = Dir.mktmpdir("giraffe-checks-test-")
    @command = Giraffe::Command.new
    @checks = Giraffe::Checks.new(config, command: command)
  end

  def teardown
    FileUtils.remove_entry(tmp)
  end

  private

  def config
    settings = {"store" => "local", "repo" => tmp, "runs_dir" => File.join(tmp, "runs"),
                "github_repo" => "example/app", "sandbox_checks" => false,
                "checks" => [[RbConfig.ruby, "-e", "exit 0"]], "spec_command" => [RbConfig.ruby, "{spec}"]}
    Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(settings))
  end

  def run_script(body)
    checks.run(tmp, commands: [[RbConfig.ruby, "-e", body]]).first
  end

  def assert_valid_bounded_excerpt(result, expected_exit:)
    excerpt = result.fetch("excerpt")
    assert_bounded_excerpt(expected_exit: expected_exit, result: result, excerpt: excerpt)
    excerpt
  end

  def assert_bounded_excerpt(expected_exit:, result:, excerpt:)
    assert_equal expected_exit, result["exit_code"]
    assert excerpt.valid_encoding?, "excerpt must remain valid UTF-8"
    assert_operator excerpt.bytesize, :<=, Giraffe::Checks::EXCERPT_LIMIT
    assert_nil PrGraph::ContentScan.violation(result, JSON.generate(result))
  end

  def run_tool(body, outputs: %w[selected], limits: {"timeout_seconds" => 10, "max_output_bytes" => 10_000})
    tool = {"argv" => [RbConfig.ruby, "-e", body], "outputs" => outputs, "limits" => limits,
            "capabilities" => {"network" => false, "writes" => false}}
    checks.run_tool(tmp, tool: tool)
  end
end
