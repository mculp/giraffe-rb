# frozen_string_literal: true

module HarnessCliFixture
  include HarnessConstants
  include HarnessDoubles

  # Runs the CLI expecting it to refuse, and returns the error it printed.
  private def cli_failure(*arguments)
    result = command.capture([RbConfig.ruby, File.join(ROOT, "bin/giraffe"), *arguments], cwd: tmp)
    refute_equal 0, result["status"]
    JSON.parse(result["stderr"]).fetch("error")
  end

  private def cli(*arguments)
    raw = command.run!([RbConfig.ruby, File.join(ROOT, "bin/giraffe"), *arguments], cwd: tmp, timeout: 120)
    JSON.parse(raw)
  end

  # `giraffe resume` as the command line runs it: the controller wraps the harness and hands it the recovery as its ready callback.
  private def resume_through_controller(run, runner:, **options)
    original = Giraffe::Harness.method(:new)
    factory = ->(target, **kwargs) { original.call(target, runner: runner, github: github, **kwargs) }
    Giraffe::Harness.stub(:new, factory) do
      Giraffe::Controller.new(options).change(run, command: "resume", args: [])
    end
  end
end
