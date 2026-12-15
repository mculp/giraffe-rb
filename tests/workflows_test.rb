# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require_relative "../lib/giraffe/control"

class WorkflowsTest < Minitest::Test
  Invalid = Giraffe::Workflows::Invalid
  Conflict = Giraffe::Workflows::Conflict

  def setup
    @dir = Dir.mktmpdir("giraffe workflow ")
    @config = Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "store" => "local", "repo" => @dir, "runs_dir" => File.join(@dir, "runs"), "github_repo" => "example/app",
      "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"], "workflow_checks" => {"Lint" => ["private-binary"]},
      "workflow_models" => ["haiku"]
    ))
    @lib = Giraffe::Workflows::Library.new(@config)
  end

  def teardown = FileUtils.remove_entry(@dir)
  def named(id, **attrs)
    {"id" => id, "name" => "Approval #{id}", "kind" => "approval", "after" => [], "before" => "PUBLISH",
     "prompt" => "Do we have sign-off?"}.merge(attrs.transform_keys(&:to_s))
  end

  def form(**changes)
    Giraffe::Workflows::Compiler::BASE.merge("id" => "local", "scope" => "personal", "version" => 0, "name" => "My flow").merge(changes.transform_keys(&:to_s))
  end

  def save(template) = @lib.save(template, @lib.index["revision"])
  def invalid(**fields) = assert_raises(Invalid) { @lib.validate(form(**fields)) }

  def test_default_and_graph_with_a_fork_and_join
    assert_equal Giraffe::Harness::ORDER, @lib.resolve["steps"]
    assert_equal [["default", "DONE"], ["giraffe-draft-pr", "PUBLISH"]], @lib.choices.map { |choice| choice.values_at("id", "finish") }
    assert_equal "PUBLISH", @lib.resolve("giraffe-draft-pr")["steps"].last
    assert_equal "DONE", @lib.validate(form(finish: "DONE"))["steps"].last
    assert_equal ["Check 1", "Lint"], @lib.index.dig("catalog", "checks")
    refute_includes @lib.index.to_json, "private-binary"
    plan = @lib.validate(form(finish: "PUBLISH", nodes: [named("w-c", after: %w[w-a w-b]), named("w-b"), named("w-a")]))
    assert_equal %w[w-b w-a w-c PUBLISH], plan["steps"].last(4)
    assert_equal ["VERIFY"], plan.dig("dependencies", "w-a")
    assert_equal ["w-c"], plan.dig("dependencies", "PUBLISH")
    refute File.exist?(@config["runs_dir"])
  end

  def chain_rows
    base = @lib.validate(form)
    grown = @lib.validate(form(nodes: [named("w-gate")])).merge("base_digest" => base["digest"])
    point = {"before" => "PUBLISH", "node_id" => "w-gate"}
    marker = {"id" => 2, "parent_revision_id" => 1, "actor" => "operator", "request_id" => "req-1",
              "insertion_point" => point, "run_id" => "r1"}
    row = ->(rev, plan, extra = {}) { {"version" => 1, "run_id" => "r1", "revision" => rev, "config" => {"workflow_snapshot" => plan}}.merge(extra) }
    [[row.(1, base), row.(2, base), row.(3, grown, "workflow_revision" => marker), row.(4, grown)], marker, base, grown]
  end

  def test_revision_chain_replays_and_progress_digest_is_stable
    rows, _, base, grown = chain_rows
    assert_equal 4, Giraffe::RunState.latest(rows)["revision"]
    assert_equal base, Giraffe::RunState.workflow_at(rows, 1)
    assert_equal grown, Giraffe::RunState.workflow_at(rows, 2)
    graph = {"artifacts" => [], "attempts" => {}, "edges" => []}
    node = {"id" => "w-x", "before" => "BUILD"}
    old = Giraffe::Workflows::Progress.new(rows[0]["config"].then { |c| {"config" => c} }, graph).subject(node)
    new = Giraffe::Workflows::Progress.new({"config" => rows[3]["config"]}, graph).subject(node)
    assert_equal old, new
  end

  def test_revision_chain_rejects_forks_gaps_rewrites_and_other_runs
    rows, marker, base, grown = chain_rows
    bad = lambda do |changes, at = 2|
      copy = Marshal.load(Marshal.dump(rows))
      copy[at]["workflow_revision"] = marker.merge(changes)
      assert_raises(Giraffe::Error) { Giraffe::RunState.latest(copy) }
    end
    bad.({"parent_revision_id" => 7})
    bad.({"id" => 4})
    bad.({"run_id" => "other"})
    bad.({"actor" => ""})
    bad.({"insertion_point" => {"before" => "VERIFY", "node_id" => "w-gate"}})
    rewritten = Marshal.load(Marshal.dump(rows))
    rewritten[3]["config"]["workflow_snapshot"] = base
    assert_raises(Giraffe::Error) { Giraffe::RunState.latest(rewritten) }
    changed = Marshal.load(Marshal.dump(rows))
    changed[2]["config"]["workflow_snapshot"] = grown.merge("finish" => "VERIFY")
    assert_raises(Giraffe::Error) { Giraffe::RunState.latest(changed) }
  end

  def test_rejects_unknown_commands_cycles_or_unsafe_options_before_writing
    invalid(nodes: [named("w-a", command: "/bin/echo")])
    invalid(nodes: [named("w-a", kind: "publish")])
    invalid(nodes: [named("w-a", after: ["BUILD"])])
    invalid(nodes: [named("w-a", after: ["w-b"]), named("w-b", after: ["w-a"])])
    invalid(nodes: [named("w-a"), named("w-a")])
    invalid(nodes: [named("w-a", after: ["w-b"]), named("w-b", before: "VERIFY")])
    invalid(nodes: [named("w-a", before: "PLAN", kind: "review")])
    invalid(nodes: [named("w-a", kind: "check", check: "executable").except("prompt")])
    invalid(nodes: [named("w-a", prompt: "ghp_" + "g" * 36)])
    invalid(settings: {"BUILD" => {"model" => "--bad"}})
    invalid(settings: {"BUILD" => {"budget" => 3.2}})
    invalid(settings: {"WORKTREE" => {"prompt" => "Write"}})
    invalid(id: "../other")
    invalid(parent: "local")
    invalid(finish: "TRIAGE")
    invalid(settings: nil)
    invalid(nodes: nil)
    invalid(finish: "PLAN", nodes: [named("w-a")])
    invalid(nodes: 25.times.map { |index| named("w-#{index}") })
    refute File.exist?(@config["runs_dir"])
  end

  def test_inheritance_is_additive_and_the_review_digest_changes_if_a_parent_changes
    parent = form(id: "payments", scope: "project", nodes: [named("w-pci")], settings: {"PLAN" => {"budget" => 1}})
    stored = save(parent)["entries"].last["template"]
    child = form(parent: "payments", nodes: [named("w-read", after: ["w-pci"])])
    first = save(child)["entries"].last["plan"]
    assert_equal %w[w-pci w-read], first["nodes"].map { |n| n["id"] }
    assert_equal 1, first.dig("settings", "PLAN", "budget")
    assert_equal [["default", 1], ["payments", 1]], first["lineage"].map { |t| t.values_at("id", "version") }
    invalid(id: "bad", parent: "payments", settings: {"PLAN" => {"budget" => 2}})
    invalid(id: "bad", parent: "payments", nodes: [named("w-pci")])
    assert_raises(Invalid) { save(stored.merge("nodes" => [])) }
    save(stored.merge("nodes" => [named("w-pci", prompt: "New policy")]))
    refute_equal first["digest"], @lib.resolve("local")["digest"]
    assert_equal "Do we have sign-off?", first.dig("nodes", 0, "prompt")
    assert_equal 2, @lib.resolve("payments")["version"]
    assert_equal 2, @lib.resolve("local")["lineage"].last["version"]
  end

  def test_check_argv_and_model_limits_are_bound_without_disclosing_the_command
    node = named("w-check", kind: "check", check: "Lint").except("prompt")
    saved = save(form(nodes: [node]))
    original = @lib.resolve("local")
    current = @config.pinned(original)
    altered = @config.data.merge("workflow_checks" => {"Lint" => ["new-binary"]})
    library = Giraffe::Workflows::Library.new(Giraffe::Config.new(altered, resolved: true))
    refute_equal original["digest"], library.resolve("local")["digest"]
    refute_includes library.index.to_json, "new-binary"
    assert_raises(Conflict) { library.save(saved["entries"].last["template"], saved["revision"]) }
    assert_raises(Invalid) { Giraffe::Config.new(current.data.merge("checks" => [["new-binary"]]), resolved: true) }
    assert_raises(Invalid) { Giraffe::Config.new(current.data.merge("call_budget_usd" => 8), resolved: true) }
    assert_raises(Invalid) { Giraffe::Config.new(@config.data.merge("workflow" => false), resolved: true) }
  end

  def test_required_prompt_is_preserved_and_a_pinned_model_cannot_be_swapped
    options = {"prompt" => "Do not skip accessibility", "model" => "haiku", "budget" => 2}
    save(form(id: "repo", scope: "repository", settings: {"PLAN" => options}))
    save(form(id: "mobile", scope: "project", parent: "repo", settings: {"PLAN" => {"prompt" => "Include phones"}}))
    invalid(parent: "mobile", settings: {"PLAN" => {"model" => "sonnet"}})
    effective = @lib.validate(form(parent: "mobile", settings: {"PLAN" => {"budget" => 1}}))
    assert_equal "Do not skip accessibility\nInclude phones", effective.dig("settings", "PLAN", "prompt")
    assert_equal "haiku", effective.dig("settings", "PLAN", "model")
    assert_equal 1, effective.dig("settings", "PLAN", "budget")
  end

  def test_an_operator_can_require_a_gate_in_the_repository_configuration
    policy = {"nodes" => [named("w-required")], "name" => "Team workflow"}
    config = Giraffe::Config.new(@config.data.merge("workflow" => policy), resolved: true)
    library = Giraffe::Workflows::Library.new(config)
    assert_equal ["w-required"], library.validate(form).dig("dependencies", "PUBLISH")
    assert_equal ["w-required"], config.pinned["workflow_snapshot"].dig("dependencies", "PUBLISH")
    policy["finish"] = "PLAN"
    assert_raises(Invalid) { library.validate(form) }
  end

  def test_concurrent_edits_have_one_winner_and_cannot_replace_the_pinned_copy
    revision = @lib.index["revision"]
    edits = %w[left right].map do |name|
      Thread.new do
        @lib.save(form(name: name), revision)
        :saved
      rescue Conflict
        :rejected
      end
    end
    assert_equal %i[rejected saved], edits.map(&:value).sort
    held = @config.pinned(@lib.resolve("local"))
    update = @lib.index["entries"].last["template"].merge("name" => "Later")
    save(update)
    refute_equal held["workflow_snapshot"]["digest"], @lib.resolve("local")["digest"]
    assert_raises(Conflict) { save(update) }
    assert_raises(Invalid) { save(form(id: "default")) }
    assert_equal "Later", @lib.resolve("local")["name"]
    assert_raises(Invalid) { @lib.resolve("../not_a_path") }
    invalid_snapshot = held["workflow_snapshot"].merge("finish" => "PLAN")
    assert_raises(Invalid) { Giraffe::Config.new(held.data.merge("workflow_snapshot" => invalid_snapshot), resolved: true) }
  end

  def test_a_stale_editor_cannot_save_into_another_repository_with_the_same_checks
    other = Giraffe::Config.new(@config.data.merge("github_repo" => "example/other"), resolved: true)
    changed = Giraffe::Workflows::Library.new(other)
    assert_raises(Conflict) { changed.save(form, @lib.index["revision"]) }
    assert_equal %w[default giraffe-draft-pr], changed.choices.map { |entry| entry["id"] }
  end

  def test_a_library_cannot_write_outside_its_own_directory
    Dir.mkdir(@config["runs_dir"])
    other = Dir.mktmpdir("sibling", @dir)
    File.symlink(other, File.join(@config["runs_dir"], ".workflows"))
    assert_raises(Invalid) { save(form) }
    assert_empty Dir.children(other)
  end

  def test_local_profile_allows_planning_and_verification_but_never_publication
    path = File.expand_path("../docs/giraffe-local.json", __dir__)
    config = Giraffe::Config.load(path, overrides: {"runs_dir" => File.join(@dir, "local-runs")})
    local = Giraffe::Workflows::Library.new(config)
    assert_equal "local", config["store"]
    assert_includes config["checks"], ["bin/test"]
    assert_includes config["checks"], ["env", "RUBOCOP_CACHE_ROOT=.giraffe/cache", "RUBOCOP_OPTS=--cache false", "bundle", "exec", "sandi"]
    assert_equal ["Test suite", "Sandi"], local.index.dig("catalog", "checks")
    assert_equal "VERIFY", local.resolve["steps"].last
    refute_includes local.resolve["steps"], "PUBLISH"
    assert_equal "PLAN", local.validate(form(finish: "PLAN"))["steps"].last
    assert_raises(Invalid) { local.save(form(finish: "PUBLISH"), local.index["revision"]) }
    assert_equal ["default"], local.index["entries"].map { |row| row["template"]["id"] }
  end
end
