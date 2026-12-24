# frozen_string_literal: true

module HarnessDeliveryFixture
  include HarnessConstants
  include HarnessDoubles

  private def post_publication_script
    data = script
    data.merge("pr_body" => data["pr_body"] * 2)
  end

  private def red_then_green_script
    data, fixed = read_fixed
    prepare_fixed(data: data, fixed: fixed)
  end

  private def read_fixed
    data = script
    data["pr_body"] = data["pr_body"] * 3
    data["pr_body"][2] = data["pr_body"][0].merge("body" => "Updated summary for the repaired candidate.")
    fixed = data["build"][0]["writes"].fetch("app.rb")
    [data, fixed]
  end

  private def prepare_fixed(data:, fixed:)
    data["build"] << {"output" => {"questions" => [], "summary" => "Fixed CI"}, "writes" => {"app.rb" => "#{fixed.chomp}\n# ci fix\n"}}
    data["review"] << data["review"][0]
    data["audit"] << data["audit"][0]
    data
  end

  private def post_attempt_order(run)
    attempts = run.coordinator.snapshot["attempts"].values.sort_by { |attempt| attempt["start_seq"] }
    attempts.map { |attempt| attempt["node"] }.drop_while { |node| node != "PUBLISH" }.drop(1).uniq
  end

  private def graph_row(run, node:) = Giraffe::GraphView.new(Giraffe::Run.load(run.path)).snapshot["nodes"].find { |row| row["id"] == node }

  private def completed_states(run, node:)
    snapshot = run.coordinator.snapshot
    snapshot["attempts"].values.filter_map do |attempt|
      snapshot.dig("manifests", attempt["attempt_id"], "result", "state") if attempt["node"] == node
    end
  end

  private def ui_delivery_runner(data, review_app:, feedback:, **overrides)
    runner, run = delivery_read_runner(data: data, overrides: overrides, feedback: feedback, review_app: review_app)
    delivery_answer_question(run: run, runner: runner)
  end

  private def delivery_read_runner(data:, overrides:, feedback:, review_app:)
    plan_visible_change(data)
    runner = Giraffe::Runners::Scripted.new(data)
    run = start(workflow: {"finish" => "DONE"}, **overrides)
    execute(run, data: runner, feedback: feedback, review_app: review_app)
    [runner, run]
  end

  private def plan_visible_change(data)
    data["plan"][0]["ui"] = true
    data["plan"][0]["test_plan"]["scenarios"] = [greeting_scenario]
  end

  private def greeting_scenario
    {"id" => "B1", "name" => "Greeting shows", "outcome_ids" => [clauses.first], "steps" => ["Open / signed out"], "expected" => "The greeting reads hello"}
  end

  private def delivery_answer_question(run:, runner:)
    run.answer(run.state["questions"].first["id"], text: "All of it is on the screen")
    [run, runner]
  end

  REVIEW_APP_SEED_SCRIPT = <<~RUBY.freeze
    abort "controller environment was inherited" if ENV.key?("LINEAR_API_KEY")
    if ENV.fetch("GIRAFFE_ACTION") == "deploy"
      File.binwrite("seed.rb", "# changed after approval\n")
      puts JSON.generate(url: "https://review.example.test", scenarios: [{name: "checkout", status: "passed"}])
    elsif ENV.fetch("GIRAFFE_ACTION") == "scenarios"
      abort "scenarios ran before the seed" unless File.exist?(ARGV.fetch(0))
      puts JSON.generate(scenarios: JSON.parse(ENV.fetch("GIRAFFE_SCENARIOS")).map { |row| {id: row["id"], status: "passed"} })
    else
      copy = ENV.fetch("GIRAFFE_SEED_FILE")
      record = {path: copy, bytes: File.binread(copy), digest: ENV.fetch("GIRAFFE_SEED_SHA256"), key: ENV.fetch("GIRAFFE_IDEMPOTENCY_KEY")}
      File.open(ARGV.fetch(0), "a") { |file| file.puts(JSON.generate(record)) }
      File.binwrite("seed.rb", record.fetch(:bytes))
    end
  RUBY

  private def seed_runner
    feedback, data, bytes = delivery_read_feedback
    log = read_log
    command = [RbConfig.ruby, "-rjson", "-e", REVIEW_APP_SEED_SCRIPT, log]
    run, runner = read_runner_for_seed_runner(data: data, feedback: feedback, command: command)
    [run, runner, feedback, bytes, log]
  end

  private def delivery_read_feedback
    @github, feedback = PostGitHub.new, CleanFeedback.new
    data = post_publication_script
    bytes = "# approved seed\r\nputs 'seeded'\n"
    data["build"][0]["writes"]["seed.rb"] = bytes
    [feedback, data, bytes]
  end

  private def read_log
    log = File.join(tmp, "seeding.jsonl")
    ENV["LINEAR_API_KEY"] = "controller-environment-sentinel"
    log
  end

  private def read_runner_for_seed_runner(data:, feedback:, command:)
    run, runner = ui_delivery_runner(data, review_app: nil, feedback: feedback, review_app_command: command, review_app_seed: "seed.rb")
    execute(run, data: runner, feedback: feedback)
    [run, runner]
  end
end
