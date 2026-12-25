# frozen_string_literal: true

require_relative "../../config"
require_relative "gh/cli"
require_relative "stage"

module Giraffe
  module Eval
    module Lifecycle
      # What the bench fixes about a Giraffe trial's config: where it works and publishes, and what a person who sets Giraffe
      # up for this shop would say once about its checks, its review bot and its page. None of it depends on the ticket.
      class GiraffeSettings
        CHECKS = {"checks" => [%w[ruby bin/check]], "spec_command" => ["ruby", "-Itest", "{spec}"],
                  "screen_checks" => [["ruby", "bin/browser-check", "--shots", "{shots}"]], "screen_check_paths" => ["web/**"]}.freeze
        REVIEW_APP = <<~RUBY.freeze
          require "#{File.expand_path('review_app', __dir__)}"
          puts JSON.generate(Giraffe::Eval::Lifecycle::ReviewApp.new(ENV).call)
        RUBY
        # Longer than the bot takes, and short enough that a run that waits for nothing ends within the trial.
        WAITS = {"bot_reviewers" => [Gh::BOT.fetch("login")], "bot_review_timeout" => 180, "poll_seconds" => 5}.freeze

        def initialize(stage)
          @stage = stage
        end

        def to_h = places.merge(CHECKS, WAITS, browser, "workflow" => {"finish" => "DONE"})

        private

        attr_reader :stage

        def places
          {"repo" => stage.repo, "runs_dir" => stage.runs_dir, "base" => "origin/main", "pr_base" => "main", "store" => "local", "github_repo" => Stage::REPO,
           "instructions" => [File.join(stage.repo, "CONTRIBUTING.md")], "shell_writes" => [*Config::DEFAULTS.fetch("shell_writes"), stage.desk]}
        end

        # PLAN writes scenarios for the review app, so it is told how this repository's are written.
        def browser
          {"review_app_command" => [stage.command("review-app", ruby: REVIEW_APP)], "skills" => {"plan" => [File.join(stage.repo, "browser", "README.md")]}}
        end
      end
    end
  end
end
