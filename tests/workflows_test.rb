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

  def save(template) = @lib.save(template, expected: @lib.index["revision"])
  def invalid(**fields) = assert_raises(Invalid) { @lib.validate(form(**fields)) }

  def compiled(**changes) = @lib.validate(form(**changes))

  def test_validate_previews_prerequisite_changes_against_the_saved_template
    save(form)
    same = @lib.validate(form(version: 1))
    # an unchanged draft lists nothing
    assert_equal [], same["preview"]["changes"]
    plan = @lib.validate(form(version: 1, removed: %w[REPRODUCE]))
    changes = plan["preview"]["changes"]
    assert_equal %w[PLAN], changes.map { |c| c["stage"] }
    assert_includes %w[lost changed gained], changes.first["change"]
    assert_includes changes.first["lost"], "REPRODUCE"
  end

  def test_validation_errors_carry_a_structured_location
    stage = assert_raises(Invalid) { @lib.validate(form(removed: %w[VERIFY])) }
    assert_equal({"stage" => "VERIFY"}, stage.location)
    edge = assert_raises(Invalid) { @lib.validate(form(edges: [{"from" => "BUILD", "to" => "BUILD"}])) }
    assert_equal({"edge" => "BUILD->BUILD"}, edge.location)
  end

  def test_explicit_edges_fan_out_join_and_removals_bridge_prerequisites
    contract = Giraffe::Workflows::Contract
    a = named("w-a", before: "VERIFY")
    b = named("w-b", before: "VERIFY")
    graph = Giraffe::Workflows::Graph.new(form(nodes: [a, b], edges: [{"from" => "BUILD", "to" => "w-a"}, {"from" => "w-a", "to" => "VERIFY"}], removed: %w[REPRODUCE]))
    refute_includes graph.steps, "REPRODUCE"
    assert_equal %w[INVESTIGATE WORKTREE], graph.dependencies["PLAN"].sort & %w[INVESTIGATE WORKTREE]
    assert_includes graph.dependencies["VERIFY"], "w-a"
    assert_includes graph.dependencies["w-a"], "BUILD"
    assert_operator graph.steps.index("w-a"), :>, graph.steps.index("BUILD")
    assert_equal %w[TRIAGE], Giraffe::Workflows::Graph.new(form(removed: %w[INVESTIGATE])).dependencies["WORKTREE"]
    assert contract.compatible?({"contract" => contract::EDGELESS_SIGNATURE, "finish" => "DONE"})
    refute_equal contract::SIGNATURE, contract::EDGELESS_SIGNATURE
  end

  def test_invalid_edges_and_removals_are_refused
    graph = ->(**c) { Giraffe::Workflows::Graph.new(form(**c)) }
    assert_raises(Invalid) { graph.call(removed: %w[BUILD]) }
    assert_raises(Invalid) { @lib.validate(form(removed: %w[BUILD])) }
    assert_raises(Invalid) { graph.call(edges: [{"from" => "VERIFY", "to" => "BUILD"}]) }
    assert_raises(Invalid) { graph.call(edges: [{"from" => "BUILD", "to" => "BUILD"}]) }
    assert_raises(Invalid) { graph.call(edges: [{"from" => "BUILD", "to" => "NOPE"}]) }
    assert_raises(Invalid) { @lib.validate(form(edges: [{"from" => "BUILD"}])) }
  end

  def test_graph_rules_name_the_stage_and_protect_required_stages
    message = ->(**c) { assert_raises(Invalid) { @lib.validate(form(**c)) }.message }
    %w[VERIFY PUBLISH CI-WATCH DONE].each { |id| assert_match(/\A#{id} is required/, message.call(removed: [id])) }
    assert_match(/\ATRIAGE is not optional/, message.call(removed: %w[TRIAGE]))
    assert_match(/BUILD/, message.call(removed: %w[BUILD]))
    assert_match(/cannot be connected to itself/, message.call(edges: [{"from" => "BUILD", "to" => "BUILD"}]))
    assert_match(/cycle through/, message.call(edges: [{"from" => "VERIFY", "to" => "BUILD"}]))
    @lib.validate(form(removed: %w[REPRODUCE DESC-SYNC]))
  end

  def test_declared_skip_needs_an_optional_stage_and_a_reason
    skip_of = ->(node, reason) { {"node" => node, "reason" => reason} }
    plan = compiled(skips: [skip_of.("REPRODUCE", "No bug to reproduce here")])
    assert_equal [skip_of.("REPRODUCE", "No bug to reproduce here")], plan["skips"]
    assert_includes plan["steps"], "REPRODUCE"
    message = ->(*entries) { assert_raises(Invalid) { @lib.validate(form(skips: entries)) }.message }
    assert_match(/needs a reason/, message.call(skip_of.("REPRODUCE", "")))
    assert_match(/needs a reason/, message.call(skip_of.("REPRODUCE", nil)))
    assert_match(/needs a reason/, message.call({"node" => "REPRODUCE"}.merge("reason" => "  ")))
    assert_match(/VERIFY is required/, message.call(skip_of.("VERIFY", "faster")))
    assert_match(/TRIAGE is not optional/, message.call(skip_of.("TRIAGE", "faster")))
    removed = assert_raises(Invalid) { @lib.validate(form(removed: %w[REPRODUCE], skips: [skip_of.("REPRODUCE", "x")])) }
    assert_match(/not in this workflow/, removed.message)
    assert_match(/only once/, message.call(skip_of.("REPRODUCE", "a"), skip_of.("REPRODUCE", "b")))
  end

  def test_declared_skip_is_read_from_the_pinned_plan_only_for_optional_stages
    run = Struct.new(:workflow).new(compiled(skips: [{"node" => "REPRODUCE", "reason" => "No bug"}]))
    conditions = Giraffe::Workflows::Conditions.new(run: run, services: nil)
    assert_equal({"rule" => "template_skip", "reason" => "No bug"}, conditions.skip_reason("REPRODUCE", context: nil))
    assert_nil conditions.skip_reason("INVESTIGATE", context: nil)
    forged = Struct.new(:workflow).new({"skips" => [{"node" => "VERIFY", "reason" => "x"}, {"node" => "INVESTIGATE", "reason" => ""}]})
    conditions = Giraffe::Workflows::Conditions.new(run: forged, services: nil)
    assert_nil conditions.skip_reason("VERIFY", context: nil)
    assert_nil conditions.skip_reason("INVESTIGATE", context: nil)
  end

  def repair_loop(**over) = {"trigger" => "VERIFY", "target" => "BUILD", "exit" => "checks_pass", "retries" => 2}.merge(over)

  def test_declared_bounded_loop_is_accepted_without_a_budget_ceiling
    @lib.validate(form(loops: [repair_loop]))
    plan = compiled(loops: [repair_loop("retries" => 1_000_000)])
    assert_equal 1_000_000, plan["loops"].first["retries"]
  end

  def test_loops_without_a_bound_exit_or_valid_shape_are_refused
    message = ->(entry) { assert_raises(Invalid) { @lib.validate(form(loops: [entry])) }.message }
    [0, -1, nil, "2", 1.5].each { |n| assert_match(/retry budget/, message.call(repair_loop("retries" => n))) }
    assert_match(/exit condition/, message.call(repair_loop("exit" => "")))
    assert_match(/exit condition/, message.call(repair_loop.except("exit")))
    assert_match(/exit condition/, message.call(repair_loop("exit" => "checks pass")), "free text is not an engine condition")
    Giraffe::Workflows::Contract::LOOP_EXITS.each { |name| @lib.validate(form(loops: [repair_loop("exit" => name)])) }
    assert_match(/return to BUILD/, message.call(repair_loop("target" => "PLAN")))
    assert_match(/cannot trigger/, message.call(repair_loop("trigger" => "BUILD")))
    assert_match(/before BUILD/, message.call(repair_loop("trigger" => "PLAN")))
    assert_raises(Invalid) { @lib.validate(form(loops: [repair_loop, repair_loop("retries" => 3)])) }
    assert_raises(Invalid) { @lib.validate(form(loops: [repair_loop("extra" => 1)])) }
  end

  def test_undeclared_cycle_is_still_refused
    assert_raises(Invalid) { @lib.validate(form(edges: [{"from" => "VERIFY", "to" => "BUILD"}])) }
  end

  def test_declared_options_per_node_are_accepted_and_undeclared_ones_name_the_node
    @lib.validate(form(settings: {"PLAN" => {"required_sections" => ["Migration", "Rollback"]},
                                  "DESC-SYNC" => {"attach_proof" => true, "prompt" => "Attach demos"}}))
    error = assert_raises(Invalid) { @lib.validate(form(settings: {"DESC-SYNC" => {"model" => "haiku"}})) }
    assert_match(/DESC-SYNC/, error.message)
    error = assert_raises(Invalid) { @lib.validate(form(settings: {"PLAN" => {"required_sections" => []}})) }
    assert_match(/PLAN required_sections/, error.message)
    assert_match(/DESC-SYNC attach_proof/, assert_raises(Invalid) { @lib.validate(form(settings: {"DESC-SYNC" => {"attach_proof" => "yes"}})) }.message)
    invalid(settings: {"PLAN" => {"allowed_tools" => ["x"]}})
  end

  def test_catalog_lists_only_declared_options_with_label_limits_and_additivity
    contract = Giraffe::Workflows::Contract
    catalog = @lib.index.fetch("catalog")
    listed = catalog.fetch("declarations")
    assert_equal contract::DECLARATIONS.map { |d| [d.node, d.key] }, listed.map { |d| d.values_at("node", "key") }
    assert_equal contract::DECLARED_NODES.sort, listed.map { |d| d["node"] }.uniq.sort
    listed.each do |entry|
      assert_includes contract::OPTION_TYPES, entry["type"]
      refute_empty entry["label"].to_s
      assert_kind_of Hash, entry["limits"]
      assert_includes [true, false], entry["additive"]
    end
    by = ->(node, key) { listed.find { |d| d["node"] == node && d["key"] == key } }
    assert_equal %w[budget model output_format prompt required_sections tools], listed.select { |d| d["node"] == "PLAN" }.map { |d| d["key"] }.sort
    assert_equal %w[attach_proof evidence_sources prompt proof_format tools], listed.select { |d| d["node"] == "DESC-SYNC" }.map { |d| d["key"] }.sort
    assert_equal contract::OPTION_TYPES.sort, listed.map { |d| d["type"] }.uniq.sort
    assert_nil by.("DESC-SYNC", "model")
    assert_nil by.("PLAN", "attach_proof")
    assert_equal 8, by.("PLAN", "required_sections").dig("limits", "max")
    assert by.("PLAN", "required_sections")["additive"]
    assert by.("DESC-SYNC", "attach_proof")["additive"]
    refute by.("PLAN", "model")["additive"]
    refute by.("PLAN", "budget")["additive"]
    assert_empty listed.select { |d| d["node"] == "WORKTREE" }
  end

  def tool(**changes)
    {"version" => "1.0", "argv" => ["selector", "--json"], "inputs" => ["candidate"], "outputs" => ["tests"],
     "capabilities" => {"network" => false, "writes" => false},
     "limits" => {"timeout_seconds" => 30, "max_output_bytes" => 10_000}}.merge(changes.transform_keys(&:to_s))
  end

  def test_workflow_tools_registry_accepts_a_valid_entry_and_rejects_malformed_ones
    Giraffe::Workflows::Settings.validate!({"workflow_tools" => {"Selector" => tool}})
    Giraffe::Workflows::Settings.validate!({})
    bad = [tool(argv: []), tool(argv: ["a\0b"]), tool(version: ""), tool(inputs: ["Bad Name"]), tool(outputs: "tests"),
      tool(capabilities: {"network" => "yes", "writes" => false}), tool(limits: {"timeout_seconds" => 0, "max_output_bytes" => 1}),
      tool(extra: 1), tool.except("limits")]
    bad.each do |entry|
      assert_raises(Invalid) { Giraffe::Workflows::Settings.validate!({"workflow_tools" => {"Selector" => entry}}) }
    end
    assert_raises(Invalid) { Giraffe::Workflows::Settings.validate!({"workflow_tools" => []}) }
  end

  def test_the_documented_sandi_tool_is_valid_and_runs_the_same_argv_as_the_required_check
    sandi = tool(argv: ["ruby", "scripts/sandi_tool.rb"], inputs: [], outputs: %w[pass counts regressed excerpt],
                 capabilities: {"network" => false, "writes" => true}, limits: {"timeout_seconds" => 1800, "max_output_bytes" => 200_000})
    Giraffe::Workflows::Settings.validate!({"workflow_tools" => {"Sandi" => sandi}})
    script = File.read(File.expand_path("../scripts/sandi_tool.rb", __dir__))
    check = JSON.parse(File.read(File.expand_path("../docs/giraffe-local.json", __dir__))).fetch("workflow_checks").fetch("Sandi")
    assert_includes script, "SANDI = %w[#{check.join(' ').sub('--cache false', '--cache\\ false')}]"
  end

  def test_tool_kind_is_placed_like_a_review_and_catalog_never_discloses_argv
    contract = Giraffe::Workflows::Contract
    # A tool runs on a built candidate, so it is placed before VERIFY or PUBLISH only.
    assert_equal contract::BEFORE.fetch("review"), contract::BEFORE.fetch("tool")
    assert_equal %w[VERIFY PUBLISH], contract::BEFORE.fetch("tool")
    refute_includes contract::BEFORE.fetch("tool"), "TRIAGE"
    config = Giraffe::Config::DEFAULTS.merge("checks" => [["true"]],"workflow_tools" => {"Selector" => tool})
    entry = contract.catalog(config).fetch("tools").first
    assert_equal %w[capabilities inputs label limits outputs version], entry.keys.sort
    refute_includes JSON.generate(contract.catalog(config)), "selector"
    refute_equal contract.execution(config), contract.execution(config.merge("workflow_tools" => {"Selector" => tool(version: "2.0")}))
    refute_equal contract.execution(config), contract.execution(config.merge("workflow_tools" => {"Selector" => tool(argv: ["other"])}))
    refute_equal contract.execution(config), contract.execution(config.merge("workflow_tools" => {"Selector" => tool(limits: {"timeout_seconds" => 5, "max_output_bytes" => 1})}))
  end

  def tool_lib
    sel = tool(outputs: ["tests"], inputs: ["candidate"])
    runner = tool(inputs: ["tests"], outputs: ["report"])
    data = @config.data.merge("workflow_tools" => {"Selector" => sel, "Runner" => runner})
    Giraffe::Workflows::Library.new(Giraffe::Config.new(data))
  end

  def tool_node(id, label, inputs = {}, **attrs)
    {"id" => id, "name" => "Tool #{id}", "kind" => "tool", "tool" => label, "inputs" => inputs,
     "after" => [], "before" => "VERIFY"}.merge(attrs.transform_keys(&:to_s))
  end

  def test_tool_nodes_bind_declared_inputs_to_literals_or_earlier_outputs
    lib = tool_lib
    link = {"from" => {"node" => "w-sel", "output" => "tests"}}
    ok = [tool_node("w-sel", "Selector", {"candidate" => {"value" => "abc"}}),
          tool_node("w-run", "Runner", {"tests" => link}, after: ["w-sel"])]
    lib.validate(form(nodes: ok))
    bad = [
      tool_node("w-sel", "Missing"),
      tool_node("w-sel", "Selector", {"bogus" => {"value" => "x"}}),
      tool_node("w-sel", "Selector", {"candidate" => {"value" => 1}}),
      tool_node("w-sel", "Selector", {"candidate" => "x"}),
      tool_node("w-sel", "Selector", argv: ["sh"]),
      tool_node("w-sel", "Selector", env: {"A" => "b"}),
      tool_node("w-sel", "Selector", cwd: "/"),
      tool_node("w-sel", "Selector", command: "ls")
    ]
    bad.each { |node| assert_raises(Invalid) { lib.validate(form(nodes: [node])) } }
    [{"node" => "w-sel", "output" => "nope"}, {"node" => "w-gone", "output" => "tests"}].each do |from|
      nodes = [ok[0], tool_node("w-run", "Runner", {"tests" => {"from" => from}}, after: ["w-sel"])]
      assert_raises(Invalid) { lib.validate(form(nodes: nodes)) }
    end
    # Same stage without an ordering link, or a link to a later node, is rejected.
    assert_raises(Invalid) { lib.validate(form(nodes: [ok[0], ok[1].merge("after" => [])])) }
    later = [ok[0].merge("before" => "PUBLISH"), ok[1]]
    assert_raises(Invalid) { lib.validate(form(nodes: later)) }
    error = assert_raises(Invalid) { lib.validate(form(nodes: [tool_node("w-x", "Missing")])) }
    assert_equal "Select a registered tool.", error.message
  end

  def test_plans_signed_before_the_tool_kind_stay_compatible
    contract = Giraffe::Workflows::Contract
    refute_equal contract::SIGNATURE, contract::PRE_TOOL_SIGNATURE
    assert contract.compatible?({"contract" => contract::PRE_TOOL_SIGNATURE, "finish" => "DONE"})
    assert contract.compatible?({"contract" => contract::SIGNATURE, "finish" => "DONE"})
    refute contract.compatible?({"contract" => "bogus", "finish" => "DONE"})
  end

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
    # The editor's preview describes a draft; a pinned snapshot never carries it.
    base = @lib.validate(form).except("preview")
    grown = @lib.validate(form(nodes: [named("w-gate")])).except("preview").merge("base_digest" => base["digest"])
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
    old = Giraffe::Workflows::Progress.new(state: rows[0]["config"].then { |c| {"config" => c} }, graph: graph).subject(node)
    new = Giraffe::Workflows::Progress.new(state: {"config" => rows[3]["config"]}, graph: graph).subject(node)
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

  def test_optional_stages_can_be_removed_from_the_default_but_not_from_a_stage_a_broader_workflow_kept
    @lib.validate(form(removed: %w[REPRODUCE INVESTIGATE]))
    save(form(id: "payments", scope: "project"))
    invalid(id: "bad", parent: "payments", removed: %w[REPRODUCE])
    @lib.validate(form(id: "mine", parent: "payments", nodes: []))
  end

  def test_inherited_loops_are_locked_and_elements_carry_their_origin
    loop_entry = {"trigger" => "VALIDATE", "target" => "BUILD", "exit" => "checks_pass", "retries" => 2}
    save(form(id: "payments", scope: "project", nodes: [named("w-pci")], loops: [loop_entry]))
    invalid(id: "bad", parent: "payments", loops: [loop_entry.merge("retries" => 3)])
    invalid(id: "bad", parent: "payments", loops: [loop_entry.merge("exit" => "no_open_findings")])
    plan = save(form(parent: "payments", nodes: [named("w-read", after: ["w-pci"])], loops: [loop_entry.merge("retries" => 1)]))["entries"].last["plan"]
    assert_equal 1, plan["loops"].first["retries"]
    assert_equal "inherited", plan.dig("origins", "nodes", "w-pci")
    assert_equal "own", plan.dig("origins", "nodes", "w-read")
    assert_equal "inherited", plan.dig("origins", "loops", "VALIDATE")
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
    assert_raises(Conflict) { library.save(saved["entries"].last["template"], expected: saved["revision"]) }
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

  def test_weakening_an_inherited_requirement_names_the_node_and_option
    save(form(id: "repo", scope: "repository", settings: {
      "PLAN" => {"required_sections" => ["Rollback"], "model" => "haiku", "budget" => 2},
      "DESC-SYNC" => {"attach_proof" => true}
    }))
    error = assert_raises(Invalid) { @lib.validate(form(parent: "repo", settings: {"DESC-SYNC" => {"attach_proof" => false}})) }
    assert_match(/DESC-SYNC attach_proof cannot be weakened/, error.message)
    error = assert_raises(Invalid) { @lib.validate(form(parent: "repo", settings: {"PLAN" => {"model" => "sonnet"}})) }
    assert_match(/PLAN model cannot be weakened/, error.message)
    error = assert_raises(Invalid) { @lib.validate(form(parent: "repo", settings: {"PLAN" => {"budget" => 3}})) }
    assert_match(/PLAN budget cannot be weakened/, error.message)
    effective = @lib.validate(form(parent: "repo", settings: {"PLAN" => {"required_sections" => ["Migration"]}}))
    assert_equal %w[Rollback Migration], effective.dig("settings", "PLAN", "required_sections")
    assert_equal true, effective.dig("settings", "DESC-SYNC", "attach_proof")
  end

  def test_pin_records_declarations_and_settings_and_verify_blocks_with_a_settings_changed_reason
    plan = @lib.validate(form(settings: {"PLAN" => {"required_sections" => ["Rollback"]}})).except("preview")
    assert_equal Giraffe::Workflows::Contract.declarations_digest(plan["settings"]), plan["declarations"]
    refute_equal Giraffe::Workflows::Contract.declarations_digest({}), plan["declarations"]
    unrelated = Giraffe::Workflows::Contract.declarations_digest({"DESC-SYNC" => {"attach_proof" => true}})
    refute_equal unrelated, plan["declarations"]
    config = @config.data.merge("workflow_snapshot" => plan)
    Giraffe::Workflows::Settings.verify!(plan, config: config)

    edited = plan.merge("settings" => {"PLAN" => {"required_sections" => []}})
    error = assert_raises(Invalid) { Giraffe::Workflows::Settings.verify!(edited, config: config) }
    assert_match(/settings changed/, error.message)

    stale = plan.merge("declarations" => "0" * 64)
    error = assert_raises(Invalid) { Giraffe::Workflows::Settings.verify!(stale, config: config) }
    assert_match(/settings changed/, error.message)
  end

  def test_a_personal_or_project_template_only_affects_runs_that_resolve_it
    save(form(id: "strict", scope: "project", settings: {"PLAN" => {"required_sections" => ["Rollback"]}}))
    assert_equal ["Rollback"], @lib.resolve("strict").dig("settings", "PLAN", "required_sections")
    refute @lib.resolve("default").dig("settings", "PLAN")&.key?("required_sections")
    elsewhere = Giraffe::Workflows::Compiler.new(config: @config, templates: {})
    assert_raises(Invalid) { elsewhere.compile("strict") }
    refute elsewhere.compile("default").dig("settings", "PLAN")&.key?("required_sections")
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
        @lib.save(form(name: name), expected: revision)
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
    assert_raises(Conflict) { changed.save(form, expected: @lib.index["revision"]) }
    assert_equal %w[default giraffe-draft-pr], changed.choices.map { |entry| entry["id"] }
  end

  def test_a_library_cannot_write_outside_its_own_directory
    Dir.mkdir(@config["runs_dir"])
    other = Dir.mktmpdir("sibling", @dir)
    File.symlink(other, File.join(@config["runs_dir"], ".workflows"))
    assert_raises(Invalid) { save(form) }
    assert_empty Dir.children(other)
  end

  def test_declared_inputs_output_formats_and_read_only_tools_are_validated_and_pinned
    tools = {
      "ReadTool" => {"version" => "1", "argv" => ["true"], "inputs" => [], "outputs" => ["ok"],
                     "capabilities" => {"network" => false, "writes" => false},
                     "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 1024}},
      "WriteTool" => {"version" => "1", "argv" => ["true"], "inputs" => [], "outputs" => ["ok"],
                      "capabilities" => {"network" => false, "writes" => true},
                      "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 1024}}
    }
    config = Giraffe::Config.new(@config.data.merge("workflow_tools" => tools), resolved: true)
    lib = Giraffe::Workflows::Library.new(config)
    plan = lib.validate(form(settings: {
      "PLAN" => {"required_sections" => ["Migration", "Rollback"], "output_format" => "detailed", "tools" => ["ReadTool"]},
      "DESC-SYNC" => {"attach_proof" => true, "evidence_sources" => %w[verification validation], "proof_format" => "checklist", "tools" => ["ReadTool"]}
    }))
    assert_equal "detailed", plan.dig("settings", "PLAN", "output_format")
    assert_equal %w[verification validation], plan.dig("settings", "DESC-SYNC", "evidence_sources")
    assert_equal "checklist", plan.dig("settings", "DESC-SYNC", "proof_format")
    # Incompatible earlier-step input, invalid output format, unregistered tool, and write-capable tool on read-only step are rejected.
    err = assert_raises(Invalid) { lib.validate(form(settings: {"DESC-SYNC" => {"evidence_sources" => ["unknown_input"]}})) }
    assert_match(/DESC-SYNC evidence_sources: choose 1 or more/, err.message)
    err = assert_raises(Invalid) { lib.validate(form(settings: {"DESC-SYNC" => {"proof_format" => "html"}})) }
    assert_match(/DESC-SYNC proof_format: choose one of/, err.message)
    err = assert_raises(Invalid) { lib.validate(form(settings: {"PLAN" => {"tools" => ["Unregistered"]}})) }
    assert_match(/PLAN tools: list 1–4 unique registered tools/, err.message)
    err = assert_raises(Invalid) { lib.validate(form(settings: {"PLAN" => {"tools" => ["WriteTool"]}})) }
    assert_match(/write capability on a read-only step/, err.message)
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
    assert_raises(Invalid) { local.save(form(finish: "PUBLISH"), expected: local.index["revision"]) }
    assert_equal ["default"], local.index["entries"].map { |row| row["template"]["id"] }
  end
end
