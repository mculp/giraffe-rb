# frozen_string_literal: true

require "minitest/autorun"
require "fileutils"
require "open3"
require "securerandom"
require "tmpdir"
require_relative "../lib/giraffe/control"
require_relative "../lib/giraffe/project/driver"

class ProjectPresetsTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir("giraffe-project-presets-")
    @repo = File.join(@dir, "app")
    FileUtils.mkdir_p(@repo)
    git("init", "-q", "-b", "main")
    git("-c", "user.name=Test", "-c", "user.email=test@example.test", "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "base")
    @runs_dir = File.join(@dir, "runs")
    @spawned = []
    @base = Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => @repo, "runs_dir" => @runs_dir, "base" => "main", "pr_base" => "main",
      "github_repo" => "example/app", "runner" => "scripted",
      "checks" => [[RbConfig.ruby, "-e", "exit 0"]], "spec_command" => [RbConfig.ruby, "{spec}"]
    )
  end

  def teardown = FileUtils.remove_entry(@dir)

  def git(*args)
    out, err, status = Open3.capture3("git", "-C", @repo, *args)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?
    out
  end

  def config_for(preset)
    config = Giraffe::Config.new(@base)
    config.pinned(Giraffe::Workflows::Library.new(config).resolve(preset))
  end

  def spawner
    lambda do |child, _revision, initial:|
      @spawned << [child.state.dig("ticket", "id"), child.state["parent_run_id"], child.config["base"], child.config["pr_base"], child.id] if initial
    end
  end

  def sample_project
    {
      "project" => {"id" => "proj-1", "name" => "Checkout", "url" => "https://linear.app/acme/project/checkout"},
      "milestones" => [{"id" => "MS-1", "name" => "Core", "issue_ids" => %w[ISS-2 ISS-1]}],
      "issues" => [
        {"id" => "ISS-2", "title" => "Second step", "description" => "Wire the checkout button", "milestone_id" => "MS-1"},
        {"id" => "ISS-1", "title" => "First step", "description" => "Add cart state", "milestone_id" => "MS-1"},
        {"id" => "ISS-3", "title" => "Third step", "description" => "Show receipt", "milestone_id" => "MS-1"}
      ],
      "blockers" => [{"blocker" => "ISS-1", "blocked" => "ISS-2"}]
    }
  end

  def start_project(preset, data = sample_project)
    config = config_for(preset)
    [config, launch_project(config, data)]
  end

  def launch_project(config, data = sample_project, workflow_id: nil)
    request = {"project" => data}.merge("workflow_id" => workflow_id).compact
    review = Giraffe::Control::ProjectReview.new(config, request.merge("action" => "review"), launcher: spawner).call
    started = Giraffe::Control::ProjectReview.new(
      config,
      request.merge("action" => "start", "request_id" => review["request_id"], "fingerprint" => review["fingerprint"]),
      launcher: spawner
    ).call
    @sha = git("rev-parse", "HEAD").strip
    Giraffe::Run.load(File.join(@runs_dir, started["run_id"], "run.jsonl"))
  end

  def child_run(id) = Giraffe::Run.load(File.join(@runs_dir, id, "run.jsonl"))

  def actions_for(config, id, action)
    observed = Giraffe::Control.new(config).call("action" => "observe", "id" => id)["run"]
    assert_includes observed["actions"], action
  end

  def test_project_prototype_launches_one_issue_run_for_all_tickets_and_finishes_after_delivery
    _config, project = start_project("giraffe-project-prototype")
    assert_equal 1, @spawned.size
    ticket_id, parent, _base, _pr_base, child_id = @spawned.first
    assert_equal "proj-1", ticket_id
    assert_equal project.id, parent
    child = child_run(child_id)
    assert_equal "issue", child.state["kind"]
    assert_equal %w[giraffe-project-prototype DONE], child.config["workflow_snapshot"].values_at("id", "finish")
    description = child.state.dig("ticket", "description")
    %w[ISS-1 ISS-2 ISS-3].each { |id| assert_includes description, id }
    assert_includes description, "Add cart state"
    assert_includes description, "Wire the checkout button"

    again = Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick
    assert_empty again["launched"]
    assert_equal 1, @spawned.size

    child.update(status: "delivered")
    final = Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick
    assert_empty final["launched"]
    assert_equal "delivered", project.reload!.state["status"]
  end

  def test_project_stack_launches_one_pr_per_ticket_in_dependency_order_on_the_previous_branch
    config, project = start_project("giraffe-project-stack")
    first_row = @spawned.first
    assert_equal ["ISS-1", project.id, @sha, "main"], first_row.first(4)
    assert_empty Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick["decisions"]
    assert_equal 1, @spawned.size

    first_id = @spawned.first.last
    git("branch", "codex/giraffe-#{first_id}", @sha)
    child_run(first_id).update(status: "delivered")
    second = Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick
    assert_equal ["ISS-2"], second["decisions"].map { |row| row["issue"] }
    assert_equal ["ISS-2", project.id, @sha, "codex/giraffe-#{first_id}"], @spawned.last.first(4)
    second_id = @spawned.last.last
    actions_for(config, second_id, "resume")

    question = {"id" => "q-1", "kind" => "question", "text" => "Which color?", "role" => "triage", "attempt_id" => "a-1"}
    child_run(second_id).update(status: "waiting_for_answers", questions: [question])
    observed = Giraffe::Control.new(config).call("action" => "observe", "id" => second_id)["run"]
    assert_includes observed["actions"], "answer"
    answered = Giraffe::Control.new(config).call("action" => "answer", "id" => second_id, "revision" => observed["revision"],
                                                "request_id" => SecureRandom.uuid, "question_id" => "q-1", "answer" => "Blue")
    assert_equal "accepted", answered["status"]
    assert_equal "Blue", child_run(second_id).state.dig("answers", "q-1", "answer")

    git("branch", "codex/giraffe-#{second_id}", @sha)
    child_run(second_id).update(status: "delivered")
    third = Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick
    assert_equal ["ISS-3"], third["decisions"].map { |row| row["issue"] }
    assert_equal [@sha, "codex/giraffe-#{second_id}"], @spawned.last[2, 2]

    child_run(@spawned.last.last).update(status: "delivered")
    final = Giraffe::Project::Driver.new(project.reload!, launcher: spawner).tick
    assert_empty final["decisions"]
    assert_equal "delivered", project.reload!.state["status"]
    assert_equal 3, @spawned.size
    assert_equal %w[ISS-1 ISS-2 ISS-3], @spawned.map(&:first)
    assert @spawned.all? { |row| child_run(row.last).config["workflow_snapshot"].values_at("id", "finish") == %w[giraffe-project-stack DONE] }
    assert @spawned.all? { |row| row[1] == project.id }
    assert @spawned.all? { |row| child_run(row.last).state["kind"] == "issue" }
  end

  def custom_config(preset, form)
    base = Giraffe::Config.new(@base)
    library = Giraffe::Workflows::Library.new(base)
    builtin = library.index["entries"].find { |entry| entry.dig("plan", "id") == preset }["template"]
    approval = {"id" => "w-approve", "kind" => "approval", "name" => "Approve publish", "before" => "PUBLISH", "after" => [], "prompt" => "Approve?"}
    template = if form == :duplicate
                 builtin.merge("id" => "custom-#{preset.split('-').last}", "name" => "Custom #{preset}", "scope" => "personal",
                               "version" => 0, "nodes" => builtin["nodes"] + [approval])
               else
                 Giraffe::Workflows::Compiler::BASE.merge("id" => "extend-#{preset.split('-').last}", "name" => "Extended #{preset}",
                                                          "scope" => "personal", "parent" => preset, "version" => 0, "finish" => "DONE",
                                                          "settings" => {}, "nodes" => [approval])
               end
    library.save(template, library.index["revision"])
    config = base.pinned(library.resolve(template["id"]))
    [config, template["id"]]
  end

  def test_duplicated_and_extended_project_presets_keep_their_project_scheduling
    {"giraffe-project-prototype" => "prototype", "giraffe-project-stack" => "stack"}.each do |preset, mode|
      %i[duplicate extend].each do |form|
        @spawned.clear
        config, id = custom_config(preset, form)
        assert_equal mode, config["workflow_snapshot"]["project_mode"]
        assert_includes config["workflow_snapshot"].dig("settings", "TRIAGE", "prompt").to_s, "project"
        project = launch_project(config)
        assert_equal 1, @spawned.size, "#{preset} #{form} launches one child first"
        expected = mode == "prototype" ? "proj-1" : "ISS-1"
        assert_equal expected, @spawned.first.first
        assert_equal mode, child_run(@spawned.first.last).config["workflow_snapshot"]["project_mode"]
        assert_equal id, child_run(@spawned.first.last).config["workflow_snapshot"]["id"]
        assert_equal project.id, @spawned.first[1]
      end
    end
  end

  def test_a_project_mode_copy_cannot_drop_delivery_or_change_its_mode
    base = Giraffe::Config.new(@base)
    library = Giraffe::Workflows::Library.new(base)
    prototype = library.index["entries"].find { |entry| entry.dig("plan", "id") == "giraffe-project-prototype" }["template"]
    copy = prototype.merge("id" => "short-project", "scope" => "personal", "version" => 0)
    assert_raises(Giraffe::Workflows::Invalid) { library.validate(copy.merge("finish" => "PUBLISH")) }
    stack_child = Giraffe::Workflows::Compiler::BASE.merge("id" => "changed-mode", "name" => "Changed", "scope" => "personal",
                                                           "parent" => prototype["id"], "version" => 0, "finish" => "DONE",
                                                           "settings" => {}, "nodes" => [], "project_mode" => "stack")
    assert_raises(Giraffe::Workflows::Invalid) { library.validate(stack_child) }
  end


  def test_project_parent_is_nil_for_a_standalone_run
    run = Struct.new(:state).new({})
    assert_nil Giraffe::Control::StackPrBase.project_parent({"runs_dir" => @runs_dir}, run)
  end

  def test_a_saved_workflow_sharing_a_preset_id_keeps_the_standard_scheduler
    config = Giraffe::Config.new(@base)
    legacy = {"id" => "giraffe-project-stack", "name" => "Legacy stack", "scope" => "personal", "parent" => "default",
              "version" => 1, "finish" => "PUBLISH", "settings" => {}, "nodes" => []}
    Giraffe::Workflows::Store.new(config).edit { |forms| forms.merge(legacy["id"] => legacy) }
    assert_nil Giraffe::Workflows::Library.new(config).resolve("giraffe-project-stack")["project_mode"]
    launch_project(config, sample_project, workflow_id: "giraffe-project-stack")
    assert_equal %w[MS-1 ISS-1 ISS-3], @spawned.map(&:first)
  end

end
