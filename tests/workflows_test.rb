# frozen_string_literal: true

require "minitest/autorun"
require_relative "support/workflow_library_helpers"

# Graph previewing, validation error locations, explicit edges, removals, and declared skips.
class WorkflowsGraphAndSkipsTest < Minitest::Test
  include WorkflowLibraryFixtures

  def test_validate_previews_prerequisite_changes_against_the_saved_template
    save(form)
    assert_equal [], lib.validate(form(version: 1))["preview"]["changes"]
    changes = lib.validate(form(version: 1, removed: %w[REPRODUCE]))["preview"]["changes"]
    assert_equal [%w[PLAN], true, true], [changes.map { |c| c["stage"] }, %w[lost changed gained].include?(changes.first["change"]), changes.first["lost"].include?("REPRODUCE")]
  end

  def test_validation_errors_carry_a_structured_location
    assert_equal({"stage" => "DONE"}, assert_raises(Invalid) { lib.validate(form(removed: %w[DONE])) }.location)
    assert_equal({"edge" => "BUILD->BUILD"}, assert_raises(Invalid) { lib.validate(form(edges: [{"from" => "BUILD", "to" => "BUILD"}])) }.location)
  end

  def test_explicit_edges_fan_out_join_and_removals_bridge_prerequisites
    graph = Giraffe::Workflows::Graph.new(form(nodes: [named("w-a", before: "VERIFY"), named("w-b", before: "VERIFY")],
                                               edges: [{"from" => "BUILD", "to" => "w-a"}, {"from" => "w-a", "to" => "VERIFY"}], removed: %w[REPRODUCE]))
    assert_explicit_edges_graph(graph)
    assert_equal %w[TRIAGE], Giraffe::Workflows::Graph.new(form(removed: %w[INVESTIGATE])).dependencies["WORKTREE"]
    assert_edgeless_contract_compatibility
  end

  def test_invalid_edges_and_removals_are_refused
    [{removed: %w[DONE]}, {edges: [{"from" => "VERIFY", "to" => "BUILD"}]}, {edges: [{"from" => "BUILD", "to" => "BUILD"}]},
     {edges: [{"from" => "BUILD", "to" => "NOPE"}]}].each { |attrs| assert_raises(Invalid) { Giraffe::Workflows::Graph.new(form(**attrs)) } }
    invalid(removed: %w[DONE])
    invalid(edges: [{"from" => "BUILD"}])
  end

  def test_graph_rules_name_the_stage_and_protect_only_the_ending
    assert_match(/\ADONE is where this workflow ends/, invalid(removed: %w[DONE]).message)
    assert_match(/Only workflow stages/, invalid(removed: %w[NOPE]).message)
    assert_match(/cannot be connected to itself/, invalid(edges: [{"from" => "BUILD", "to" => "BUILD"}]).message)
    assert_match(/cycle through/, invalid(edges: [{"from" => "VERIFY", "to" => "BUILD"}]).message)
    lib.validate(form(removed: %w[REPRODUCE DESC-SYNC]))
  end

  def test_declared_skip_needs_an_optional_stage_and_a_reason
    plan = compiled(skips: [{"node" => "REPRODUCE", "reason" => "No bug to reproduce here"}])
    assert_equal [[{"node" => "REPRODUCE", "reason" => "No bug to reproduce here"}, Giraffe::Workflows::InlineResearch::SKIP], true], [plan["skips"], plan["steps"].include?("REPRODUCE")]
    assert_invalid_skip_reasons
    assert_match(/not in this workflow/, invalid(removed: %w[REPRODUCE], skips: [{"node" => "REPRODUCE", "reason" => "x"}]).message)
    assert_match(/only once/, invalid(skips: [{"node" => "REPRODUCE", "reason" => "a"}, {"node" => "REPRODUCE", "reason" => "b"}]).message)
  end

  def test_declared_skip_is_read_from_the_pinned_plan_only_for_optional_stages
    conditions = Giraffe::Workflows::Conditions.new(run: Struct.new(:workflow).new(compiled(skips: [{"node" => "REPRODUCE", "reason" => "No bug"}], settings: {"INVESTIGATE" => {"enabled" => true}})), services: nil)
    assert_equal [{"rule" => "template_skip", "reason" => "No bug"}, nil], [conditions.skip_reason("REPRODUCE", context: nil), conditions.skip_reason("INVESTIGATE", context: nil)]
    forged = Giraffe::Workflows::Conditions.new(run: Struct.new(:workflow).new({"skips" => [{"node" => "w-a", "reason" => "x"}, {"node" => "INVESTIGATE", "reason" => ""}]}), services: nil)
    assert_equal [nil, nil], [forged.skip_reason("w-a", context: nil), forged.skip_reason("INVESTIGATE", context: nil)]
  end

  private

  def assert_explicit_edges_graph(graph)
    refute_includes graph.steps, "REPRODUCE"
    assert_equal %w[INVESTIGATE WORKTREE], graph.dependencies["PLAN"].sort & %w[INVESTIGATE WORKTREE]
    assert_equal [true, true], [graph.dependencies["VERIFY"].include?("w-a"), graph.dependencies["w-a"].include?("BUILD")]
    assert_operator graph.steps.index("w-a"), :>, graph.steps.index("BUILD")
  end

  def assert_edgeless_contract_compatibility
    contract = Giraffe::Workflows::Contract
    assert contract.compatible?({"contract" => contract::EDGELESS_SIGNATURE, "finish" => "DONE"})
    refute_equal contract::SIGNATURE, contract::EDGELESS_SIGNATURE
  end

  def assert_invalid_skip_reasons
    ["", nil, "  "].each { |reason| assert_match(/needs a reason/, invalid(skips: [{"node" => "REPRODUCE", "reason" => reason}]).message) }
    assert_match(/DONE is where this workflow ends/, invalid(skips: [{"node" => "DONE", "reason" => "faster"}]).message)
  end
end

# Bounded repair loops, declared stage options, and option catalog metadata.
class WorkflowsLoopsAndOptionsTest < Minitest::Test
  include WorkflowLibraryFixtures

  def test_declared_bounded_loop_is_accepted_without_a_budget_ceiling
    lib.validate(form(loops: [repair_loop]))
    assert_equal 1_000_000, compiled(loops: [repair_loop("retries" => 1_000_000)])["loops"].first["retries"]
  end

  def test_loops_without_a_bound_exit_or_valid_shape_are_refused
    [0, -1, nil, "2", 1.5].each { |n| assert_match(/retry budget/, invalid(loops: [repair_loop("retries" => n)]).message) }
    assert_loop_exit_and_shape_refusals
    Giraffe::Workflows::Contract::LOOP_EXITS.each { |name| lib.validate(form(loops: [repair_loop("exit" => name)])) }
    invalid(loops: [repair_loop, repair_loop("retries" => 3)])
    invalid(loops: [repair_loop("extra" => 1)])
  end

  def test_undeclared_cycle_is_still_refused
    invalid(edges: [{"from" => "VERIFY", "to" => "BUILD"}])
  end

  def test_declared_options_per_node_are_accepted_and_undeclared_ones_name_the_node
    lib.validate(form(settings: {"PLAN" => {"required_sections" => %w[Migration Rollback]}, "DESC-SYNC" => {"attach_proof" => true, "prompt" => "Attach demos"}}))
    assert_match(/DESC-SYNC/, invalid(settings: {"DESC-SYNC" => {"model" => "haiku"}}).message)
    assert_match(/PLAN required_sections/, invalid(settings: {"PLAN" => {"required_sections" => []}}).message)
    assert_match(/DESC-SYNC attach_proof/, invalid(settings: {"DESC-SYNC" => {"attach_proof" => "yes"}}).message)
    invalid(settings: {"PLAN" => {"allowed_tools" => ["x"]}})
  end

  def test_catalog_lists_only_declared_options_with_label_limits_and_additivity
    listed = lib.index.fetch("catalog").fetch("declarations")
    assert_catalog_declarations_shape(listed)
    assert_catalog_node_keys(listed)
    assert_catalog_additivity(listed)
  end

  private

  def assert_loop_exit_and_shape_refusals
    assert_match(/exit condition/, invalid(loops: [repair_loop("exit" => "")]).message)
    assert_match(/exit condition/, invalid(loops: [repair_loop.except("exit")]).message)
    assert_match(/exit condition/, invalid(loops: [repair_loop("exit" => "checks pass")]).message)
    assert_match(/return to BUILD/, invalid(loops: [repair_loop("target" => "PLAN")]).message)
    assert_equal [true, true], [invalid(loops: [repair_loop("trigger" => "BUILD")]).message.match?(/cannot trigger/), invalid(loops: [repair_loop("trigger" => "PLAN")]).message.match?(/before BUILD/)]
  end

  def assert_catalog_declarations_shape(listed)
    contract = Giraffe::Workflows::Contract
    assert_equal contract::DECLARATIONS.map { |d| [d.node, d.key] }, listed.map { |d| d.values_at("node", "key") }
    assert_equal [contract::DECLARED_NODES.sort, contract::OPTION_TYPES.sort], [listed.map { |d| d["node"] }.uniq.sort, listed.map { |d| d["type"] }.uniq.sort]
    listed.each { |entry| assert_catalog_entry(entry, types: contract::OPTION_TYPES) }
  end

  def assert_catalog_entry(entry, types:)
    assert_includes types, entry["type"]
    refute_empty entry["label"].to_s
    assert_kind_of Hash, entry["limits"]
    assert_includes [true, false], entry["additive"]
  end

  def assert_catalog_node_keys(listed)
    assert_equal %w[budget model output_format prompt required_sections tools], listed.select { |d| d["node"] == "PLAN" }.map { |d| d["key"] }.sort
    assert_equal %w[attach_proof evidence_sources prompt proof_format tools], listed.select { |d| d["node"] == "DESC-SYNC" }.map { |d| d["key"] }.sort
    assert_empty listed.select { |d| d["node"] == "WORKTREE" }
  end

  def assert_catalog_additivity(listed)
    find = ->(node, key) { listed.find { |d| d["node"] == node && d["key"] == key } }
    assert_equal [nil, nil, 8], [find.("DESC-SYNC", "model"), find.("PLAN", "attach_proof"), find.("PLAN", "required_sections").dig("limits", "max")]
    assert_equal [true, true, false, false], [find.("PLAN", "required_sections")["additive"], find.("DESC-SYNC", "attach_proof")["additive"],
                                              find.("PLAN", "model")["additive"], find.("PLAN", "budget")["additive"]]
  end
end

# Tool registry validation, Sandi tool alignment, tool placement/redaction, input binding, and compatibility.
class WorkflowsToolsTest < Minitest::Test
  include WorkflowLibraryFixtures

  def test_workflow_tools_registry_accepts_a_valid_entry_and_rejects_malformed_ones
    Giraffe::Workflows::Settings.validate!({"workflow_tools" => {"Selector" => tool}})
    Giraffe::Workflows::Settings.validate!({})
    malformed_tools.each { |entry| assert_raises(Invalid) { Giraffe::Workflows::Settings.validate!({"workflow_tools" => {"Selector" => entry}}) } }
    assert_raises(Invalid) { Giraffe::Workflows::Settings.validate!({"workflow_tools" => []}) }
  end

  def test_the_documented_sandi_tool_is_valid_and_runs_the_same_argv_as_the_required_check
    sandi = tool(argv: ["ruby", "scripts/sandi_tool.rb"], inputs: [], outputs: %w[pass counts regressed excerpt],
                 capabilities: {"network" => false, "writes" => true}, limits: {"timeout_seconds" => 1800, "max_output_bytes" => 200_000})
    Giraffe::Workflows::Settings.validate!({"workflow_tools" => {"Sandi" => sandi}})
    require_relative "../lib/pr_graph/cli/sandi_tool"
    assert_equal JSON.parse(File.read(File.expand_path("../docs/giraffe-local.json", __dir__))).fetch("workflow_checks").fetch("Sandi"), PrGraph::Cli::SandiTool::SANDI
  end

  def test_tool_kind_is_placed_like_a_review_and_catalog_never_discloses_argv
    contract = Giraffe::Workflows::Contract
    assert_equal [contract::SIGNED_BEFORE.fetch("review"), %w[VERIFY PUBLISH], false], [contract::SIGNED_BEFORE.fetch("tool"), contract::SIGNED_BEFORE.fetch("tool"), contract::SIGNED_BEFORE.fetch("tool").include?("TRIAGE")]
    cfg = Giraffe::Config::DEFAULTS.merge("checks" => [["true"]], "workflow_tools" => {"Selector" => tool})
    assert_tool_catalog_redacted(cfg, contract: contract)
    assert_tool_execution_digest_changes(cfg, contract: contract)
  end

  def test_tool_nodes_bind_declared_inputs_to_literals_or_earlier_outputs
    active = tool_lib
    ok = [tool_node("w-sel", label: "Selector", inputs: {"candidate" => {"value" => "abc"}}), tool_node("w-run", label: "Runner", inputs: {"tests" => {"from" => {"node" => "w-sel", "output" => "tests"}}}, after: ["w-sel"])]
    active.validate(form(nodes: ok))
    assert_bad_tool_nodes(active, ok: ok)
    assert_equal "Select a registered tool.", assert_raises(Invalid) { active.validate(form(nodes: [tool_node("w-x", label: "Missing")])) }.message
  end

  def test_plans_signed_before_the_tool_kind_stay_compatible
    contract = Giraffe::Workflows::Contract
    refute_equal contract::SIGNATURE, contract::PRE_TOOL_SIGNATURE
    %w[PRE_TOOL_SIGNATURE SIGNATURE FOUR_OPTIONAL_SIGNATURE].each { |name| assert contract.compatible?({"contract" => contract.const_get(name), "finish" => "DONE"}), name }
    refute contract.compatible?({"contract" => "bogus", "finish" => "DONE"})
  end

  private

  def malformed_tools
    [tool(argv: []), tool(argv: ["a\0b"]), tool(version: ""), tool(inputs: ["Bad Name"]), tool(outputs: "tests"),
     tool(capabilities: {"network" => "yes", "writes" => false}), tool(limits: {"timeout_seconds" => 0, "max_output_bytes" => 1}), tool(extra: 1), tool.except("limits")]
  end

  def assert_tool_catalog_redacted(cfg, contract:)
    assert_equal %w[capabilities inputs label limits outputs version], contract.catalog(cfg).fetch("tools").first.keys.sort
    refute_includes JSON.generate(contract.catalog(cfg)), "selector"
  end

  def assert_tool_execution_digest_changes(cfg, contract:)
    [tool(version: "2.0"), tool(argv: ["other"]), tool(limits: {"timeout_seconds" => 5, "max_output_bytes" => 1})].each do |variant|
      refute_equal contract.execution(cfg), contract.execution(cfg.merge("workflow_tools" => {"Selector" => variant}))
    end
  end

  def assert_bad_tool_nodes(active, ok:)
    bad_tool_node_list.each { |node| assert_raises(Invalid) { active.validate(form(nodes: [node])) } }
    [{"node" => "w-sel", "output" => "nope"}, {"node" => "w-gone", "output" => "tests"}].each { |from| assert_raises(Invalid) { active.validate(form(nodes: [ok[0], tool_node("w-run", label: "Runner", inputs: {"tests" => {"from" => from}}, after: ["w-sel"])])) } }
    assert_raises(Invalid) { active.validate(form(nodes: [ok[0], ok[1].merge("after" => [])])) }
    assert_raises(Invalid) { active.validate(form(nodes: [ok[0].merge("before" => "PUBLISH"), ok[1]])) }
  end

  def bad_tool_node_list
    [tool_node("w-sel", label: "Missing"), tool_node("w-sel", label: "Selector", inputs: {"bogus" => {"value" => "x"}}),
     tool_node("w-sel", label: "Selector", inputs: {"candidate" => {"value" => 1}}), tool_node("w-sel", label: "Selector", inputs: {"candidate" => "x"}),
     tool_node("w-sel", label: "Selector", argv: ["sh"]), tool_node("w-sel", label: "Selector", env: {"A" => "b"}),
     tool_node("w-sel", label: "Selector", cwd: "/"), tool_node("w-sel", label: "Selector", command: "ls")]
  end
end

# Fork/join ordering, revision chain integrity, unsafe options refusal, and additive template inheritance.
class WorkflowsRevisionAndInheritanceTest < Minitest::Test
  include WorkflowLibraryFixtures

  def test_default_and_graph_with_a_fork_and_join
    choices = [%w[default DONE], %w[giraffe-deep-investigate DONE], %w[giraffe-draft-pr PUBLISH], %w[giraffe-project-prototype DONE], %w[giraffe-project-stack DONE], %w[adopt-pr PLAN]]
    assert_equal [Giraffe::Harness::ORDER, choices, "PUBLISH", "DONE"], [lib.resolve["steps"], lib.choices.map { |c| c.values_at("id", "finish") }, lib.resolve("giraffe-draft-pr")["steps"].last, lib.validate(form(finish: "DONE"))["steps"].last]
    assert_equal [["Check 1", "Lint"], false], [lib.index.dig("catalog", "checks"), lib.index.to_json.include?("private-binary")]
    plan = lib.validate(form(finish: "PUBLISH", nodes: [named("w-c", after: %w[w-a w-b]), named("w-b"), named("w-a")]))
    assert_equal [%w[w-b w-a w-c PUBLISH], ["VERIFY"], ["w-c"], false], [plan["steps"].last(4), plan.dig("dependencies", "w-a"), plan.dig("dependencies", "PUBLISH"), File.exist?(config["runs_dir"])]
  end

  def test_revision_chain_replays_and_progress_digest_is_stable
    rows, _, base, grown = chain_rows
    assert_equal [4, base, grown], [Giraffe::RunState.latest(rows)["revision"], Giraffe::RunState.workflow_at(rows, position: 1), Giraffe::RunState.workflow_at(rows, position: 2)]
    graph, node = {"artifacts" => [], "attempts" => {}, "edges" => []}, {"id" => "w-x", "kind" => "question", "before" => "BUILD"}
    old = Giraffe::Workflows::Progress.new(state: {"config" => rows[0]["config"]}, graph: graph).subject(node)
    assert_equal old, Giraffe::Workflows::Progress.new(state: {"config" => rows[3]["config"]}, graph: graph).subject(node)
  end

  def test_revision_chain_rejects_forks_gaps_rewrites_and_other_runs
    rows, marker, base, grown = chain_rows
    [{"parent_revision_id" => 7}, {"id" => 4}, {"run_id" => "other"}, {"actor" => ""},
     {"insertion_point" => {"before" => "VERIFY", "node_id" => "w-gate"}}].each { |changes| assert_bad_marker(rows, marker: marker, changes: changes) }
    assert_bad_snapshot_rewrite(rows, index: 3, snapshot: base)
    assert_bad_snapshot_rewrite(rows, index: 2, snapshot: grown.merge("finish" => "VERIFY"))
  end

  def test_rejects_unknown_commands_cycles_or_unsafe_options_before_writing
    unsafe_node_forms.each { |attrs| invalid(**attrs) }
    unsafe_template_forms.each { |attrs| invalid(**attrs) }
    refute File.exist?(config["runs_dir"])
  end

  def test_optional_stages_can_be_removed_from_the_default_but_not_from_a_stage_a_broader_workflow_kept
    lib.validate(form(removed: %w[REPRODUCE INVESTIGATE]))
    save(form(id: "payments", scope: "project"))
    invalid(id: "bad", parent: "payments", removed: %w[REPRODUCE])
    lib.validate(form(id: "mine", parent: "payments", nodes: []))
  end

  def test_inherited_loops_are_locked_and_elements_carry_their_origin
    entry = {"trigger" => "VALIDATE", "target" => "BUILD", "exit" => "checks_pass", "retries" => 2}
    save(form(id: "payments", scope: "project", nodes: [named("w-pci")], loops: [entry]))
    [entry.merge("retries" => 3), entry.merge("exit" => "no_open_findings")].each { |bad| invalid(id: "bad", parent: "payments", loops: [bad]) }
    plan = save(form(parent: "payments", nodes: [named("w-read", after: ["w-pci"])], loops: [entry.merge("retries" => 1)]))["entries"].last["plan"]
    assert_equal [1, "inherited", "own", "inherited"], [plan["loops"].first["retries"], plan.dig("origins", "nodes", "w-pci"), plan.dig("origins", "nodes", "w-read"), plan.dig("origins", "loops", "VALIDATE")]
  end

  def test_inheritance_is_additive_and_the_review_digest_changes_if_a_parent_changes
    stored = save(form(id: "payments", scope: "project", nodes: [named("w-pci")], settings: {"PLAN" => {"budget" => 1}}))["entries"].last["template"]
    first = save(form(parent: "payments", nodes: [named("w-read", after: ["w-pci"])]))["entries"].last["plan"]
    assert_equal [%w[w-pci w-read], 1, [["default", 1], ["payments", 1]]], [first["nodes"].map { |n| n["id"] }, first.dig("settings", "PLAN", "budget"), first["lineage"].map { |t| t.values_at("id", "version") }]
    assert_parent_edit_updates_digest(stored, first: first)
  end

  private

  def assert_bad_marker(rows, marker:, changes:)
    copy = Marshal.load(Marshal.dump(rows))
    copy[2]["workflow_revision"] = marker.merge(changes)
    assert_raises(Giraffe::Error) { Giraffe::RunState.latest(copy) }
  end

  def assert_bad_snapshot_rewrite(rows, index:, snapshot:)
    copy = Marshal.load(Marshal.dump(rows))
    copy[index]["config"]["workflow_snapshot"] = snapshot
    assert_raises(Giraffe::Error) { Giraffe::RunState.latest(copy) }
  end

  def unsafe_node_forms
    [{nodes: [named("w-a", command: "/bin/echo")]}, {nodes: [named("w-a", kind: "publish")]}, {nodes: [named("w-a", after: ["BUILD"])]},
     {nodes: [named("w-a", after: ["w-b"]), named("w-b", after: ["w-a"])]}, {nodes: [named("w-a"), named("w-a")]},
     {nodes: [named("w-a", before: "VERIFY", after: ["w-b"]), named("w-b", before: "PUBLISH")]}, {nodes: [named("w-a", before: "PLAN", kind: "review")]},
     {nodes: [named("w-a", kind: "check", check: "executable").except("prompt")]}, {nodes: [named("w-a", prompt: "ghp_" + "g" * 36)]}]
  end

  def unsafe_template_forms
    [{settings: {"BUILD" => {"model" => "--bad"}}}, {settings: {"BUILD" => {"budget" => 3.2}}}, {settings: {"WORKTREE" => {"prompt" => "Write"}}},
     {id: "../other"}, {parent: "local"}, {finish: "TRIAGE"}, {settings: nil}, {nodes: nil},
     {finish: "PLAN", nodes: [named("w-a")]}, {nodes: 25.times.map { |index| named("w-#{index}") }}]
  end

  def assert_parent_edit_updates_digest(stored, first:)
    invalid(id: "bad", parent: "payments", settings: {"PLAN" => {"budget" => 2}})
    invalid(id: "bad", parent: "payments", nodes: [named("w-pci")])
    assert_raises(Invalid) { save(stored.merge("nodes" => [])) }
    save(stored.merge("nodes" => [named("w-pci", prompt: "New policy")]))
    assert_equal [false, "Do we have sign-off?", 2, 2], [first["digest"] == lib.resolve("local")["digest"], first.dig("nodes", 0, "prompt"), lib.resolve("payments")["version"], lib.resolve("local")["lineage"].last["version"]]
  end
end

# Policy binding, weakening checks, declaration verification, and template scoping.
class WorkflowsPolicyTest < Minitest::Test
  include WorkflowLibraryFixtures

  def test_check_argv_and_model_limits_are_bound_without_disclosing_the_command
    saved = save(form(nodes: [named("w-check", kind: "check", check: "Lint").except("prompt")]))
    original, current = lib.resolve("local"), config.pinned(lib.resolve("local"))
    library = Giraffe::Workflows::Library.new(Giraffe::Config.new(config.data.merge("workflow_checks" => {"Lint" => ["new-binary"]}), resolved: true))
    assert_equal [false, false], [original["digest"] == library.resolve("local")["digest"], library.index.to_json.include?("new-binary")]
    assert_bound_config_refusals(library, saved: saved, current: current)
  end

  def test_required_prompt_is_preserved_and_a_pinned_model_cannot_be_swapped
    save(form(id: "repo", scope: "repository", settings: {"PLAN" => {"prompt" => "Do not skip accessibility", "model" => "haiku", "budget" => 2}}))
    save(form(id: "mobile", scope: "project", parent: "repo", settings: {"PLAN" => {"prompt" => "Include phones"}}))
    invalid(parent: "mobile", settings: {"PLAN" => {"model" => "sonnet"}})
    effective = lib.validate(form(parent: "mobile", settings: {"PLAN" => {"budget" => 1}}))
    assert_equal ["Do not skip accessibility\nInclude phones", "haiku", 1], effective.dig("settings", "PLAN").values_at("prompt", "model", "budget")
  end

  def test_weakening_an_inherited_requirement_names_the_node_and_option
    save(form(id: "repo", scope: "repository", settings: {"PLAN" => {"required_sections" => ["Rollback"], "model" => "haiku", "budget" => 2}, "DESC-SYNC" => {"attach_proof" => true}}))
    assert_weakening_messages
    effective = lib.validate(form(parent: "repo", settings: {"PLAN" => {"required_sections" => ["Migration"]}}))
    assert_equal [%w[Rollback Migration], true], [effective.dig("settings", "PLAN", "required_sections"), effective.dig("settings", "DESC-SYNC", "attach_proof")]
  end

  def test_pin_records_declarations_and_settings_and_verify_blocks_with_a_settings_changed_reason
    plan = lib.validate(form(settings: {"PLAN" => {"required_sections" => ["Rollback"]}})).except("preview")
    assert_declaration_digests(plan)
    cfg = config.data.merge("workflow_snapshot" => plan)
    Giraffe::Workflows::Settings.verify!(plan, config: cfg)
    assert_verify_blocks_tampered_settings(plan, cfg: cfg)
  end

  def test_a_personal_or_project_template_only_affects_runs_that_resolve_it
    save(form(id: "strict", scope: "project", settings: {"PLAN" => {"required_sections" => ["Rollback"]}}))
    assert_equal [["Rollback"], false], [lib.resolve("strict").dig("settings", "PLAN", "required_sections"), lib.resolve("default").dig("settings", "PLAN")&.key?("required_sections") || false]
    elsewhere = Giraffe::Workflows::Compiler.new(config: config, templates: {})
    assert_raises(Invalid) { elsewhere.compile("strict") }
    refute elsewhere.compile("default").dig("settings", "PLAN")&.key?("required_sections")
  end

  def test_an_operator_can_require_a_gate_in_the_repository_configuration
    policy = {"nodes" => [named("w-required")], "name" => "Team workflow"}
    cfg = Giraffe::Config.new(config.data.merge("workflow" => policy), resolved: true)
    library = Giraffe::Workflows::Library.new(cfg)
    assert_equal [["w-required"], ["w-required"]], [library.validate(form).dig("dependencies", "PUBLISH"), cfg.pinned["workflow_snapshot"].dig("dependencies", "PUBLISH")]
    assert_raises(Invalid) { policy["finish"] = "PLAN"; library.validate(form) }
  end

  def test_a_repository_that_drops_publish_offers_no_draft_pr_preset
    [{"removed" => ["PUBLISH"]}, {"skips" => [{"node" => "PUBLISH", "reason" => "Local only"}]}].each do |policy|
      library = Giraffe::Workflows::Library.new(Giraffe::Config.new(config.data.merge("workflow" => policy), resolved: true))
      assert_equal %w[default giraffe-deep-investigate adopt-pr], library.choices.map { |entry| entry["id"] }
    end
  end

  private

  def assert_bound_config_refusals(library, saved:, current:)
    assert_raises(Conflict) { library.save(saved["entries"].last["template"], expected: saved["revision"]) }
    assert_raises(Invalid) { Giraffe::Config.new(current.data.merge("checks" => [["new-binary"]]), resolved: true) }
    assert_raises(Invalid) { Giraffe::Config.new(current.data.merge("call_budget_usd" => 8), resolved: true) }
    assert_raises(Invalid) { Giraffe::Config.new(config.data.merge("workflow" => false), resolved: true) }
  end

  def assert_weakening_messages
    assert_match(/DESC-SYNC attach_proof cannot be weakened/, invalid(parent: "repo", settings: {"DESC-SYNC" => {"attach_proof" => false}}).message)
    assert_match(/PLAN model cannot be weakened/, invalid(parent: "repo", settings: {"PLAN" => {"model" => "sonnet"}}).message)
    assert_match(/PLAN budget cannot be weakened/, invalid(parent: "repo", settings: {"PLAN" => {"budget" => 3}}).message)
  end

  def assert_declaration_digests(plan)
    assert_equal Giraffe::Workflows::Contract.declarations_digest(plan["settings"]), plan["declarations"]
    refute_equal Giraffe::Workflows::Contract.declarations_digest({}), plan["declarations"]
    refute_equal Giraffe::Workflows::Contract.declarations_digest({"DESC-SYNC" => {"attach_proof" => true}}), plan["declarations"]
  end

  def assert_verify_blocks_tampered_settings(plan, cfg:)
    assert_match(/settings changed/, assert_raises(Invalid) { Giraffe::Workflows::Settings.verify!(plan.merge("settings" => {"PLAN" => {"required_sections" => []}}), config: cfg) }.message)
    assert_match(/settings changed/, assert_raises(Invalid) { Giraffe::Workflows::Settings.verify!(plan.merge("declarations" => "0" * 64), config: cfg) }.message)
  end
end

# Concurrent template saves, cross-repo isolation, symlink protection, step tools, and local profile.
class WorkflowsConcurrencyAndProfileTest < Minitest::Test
  include WorkflowLibraryFixtures

  def test_concurrent_edits_have_one_winner_and_cannot_replace_the_pinned_copy
    revision = lib.index["revision"]
    assert_equal %i[rejected saved], %w[left right].map { |name| Thread.new { save_concurrent(name, revision: revision) } }.map(&:value).sort
    held, update = config.pinned(lib.resolve("local")), lib.index["entries"].last["template"].merge("name" => "Later")
    save(update)
    assert_concurrent_followup(held, update: update)
  end

  def test_a_stale_editor_cannot_save_into_another_repository_with_the_same_checks
    changed = Giraffe::Workflows::Library.new(Giraffe::Config.new(config.data.merge("github_repo" => "example/other"), resolved: true))
    assert_raises(Conflict) { changed.save(form, expected: lib.index["revision"]) }
    assert_equal %w[default giraffe-deep-investigate giraffe-draft-pr giraffe-project-prototype giraffe-project-stack adopt-pr], changed.choices.map { |entry| entry["id"] }
  end

  def test_a_library_cannot_write_outside_its_own_directory
    Dir.mkdir(config["runs_dir"])
    other = Dir.mktmpdir("sibling", dir)
    File.symlink(other, File.join(config["runs_dir"], ".workflows"))
    assert_raises(Invalid) { save(form) }
    assert_empty Dir.children(other)
  end

  def test_declared_inputs_output_formats_and_read_only_tools_are_validated_and_pinned
    library = Giraffe::Workflows::Library.new(Giraffe::Config.new(config.data.merge("workflow_tools" => read_write_tools), resolved: true))
    plan = library.validate(form(settings: {"PLAN" => {"required_sections" => %w[Migration Rollback], "output_format" => "detailed", "tools" => ["ReadTool"]},
                                            "DESC-SYNC" => {"attach_proof" => true, "evidence_sources" => %w[verification validation], "proof_format" => "checklist", "tools" => ["ReadTool"]}}))
    assert_equal ["detailed", %w[verification validation], "checklist"], [plan.dig("settings", "PLAN", "output_format"), plan.dig("settings", "DESC-SYNC", "evidence_sources"), plan.dig("settings", "DESC-SYNC", "proof_format")]
    assert_step_tool_refusals(library)
  end

  def test_local_profile_allows_planning_and_verification_but_never_publication
    local_cfg = Giraffe::Config.load(File.expand_path("../docs/giraffe-local.json", __dir__), overrides: {"runs_dir" => File.join(dir, "local-runs")})
    local = Giraffe::Workflows::Library.new(local_cfg)
    assert_local_profile_checks(local_cfg, local: local)
    assert_equal ["VERIFY", false, "PLAN"], [local.resolve["steps"].last, local.resolve["steps"].include?("PUBLISH"), local.validate(form(finish: "PLAN"))["steps"].last]
    assert_equal [%w[default giraffe-deep-investigate adopt-pr], true], [local.index["entries"].map { |row| row["template"]["id"] }, assert_raises(Invalid) { local.save(form(finish: "PUBLISH"), expected: local.index["revision"]) }.is_a?(Invalid)]
  end

  private

  def save_concurrent(name, revision:)
    lib.save(form(name: name), expected: revision)
    :saved
  rescue Conflict
    :rejected
  end

  def assert_concurrent_followup(held, update:)
    refute_equal held["workflow_snapshot"]["digest"], lib.resolve("local")["digest"]
    assert_raises(Conflict) { save(update) }
    assert_raises(Invalid) { save(form(id: "default")) }
    assert_equal "Later", lib.resolve("local")["name"]
    assert_invalid_resolve_and_snapshot(held)
  end

  def assert_invalid_resolve_and_snapshot(held)
    assert_raises(Invalid) { lib.resolve("../not_a_path") }
    assert_raises(Invalid) { Giraffe::Config.new(held.data.merge("workflow_snapshot" => held["workflow_snapshot"].merge("finish" => "PLAN")), resolved: true) }
  end

  def read_write_tools
    base = {"version" => "1", "argv" => ["true"], "inputs" => [], "outputs" => ["ok"], "limits" => {"timeout_seconds" => 10, "max_output_bytes" => 1024}}
    {"ReadTool" => base.merge("capabilities" => {"network" => false, "writes" => false}),
     "WriteTool" => base.merge("capabilities" => {"network" => false, "writes" => true})}
  end

  def assert_step_tool_refusals(library)
    assert_match(/DESC-SYNC evidence_sources: choose 1 or more/, assert_raises(Invalid) { library.validate(form(settings: {"DESC-SYNC" => {"evidence_sources" => ["unknown_input"]}})) }.message)
    assert_match(/DESC-SYNC proof_format: choose one of/, assert_raises(Invalid) { library.validate(form(settings: {"DESC-SYNC" => {"proof_format" => "html"}})) }.message)
    assert_match(/PLAN tools: list 1–4 unique registered tools/, assert_raises(Invalid) { library.validate(form(settings: {"PLAN" => {"tools" => ["Unregistered"]}})) }.message)
    assert_match(/write capability on a read-only step/, assert_raises(Invalid) { library.validate(form(settings: {"PLAN" => {"tools" => ["WriteTool"]}})) }.message)
  end

  def assert_local_profile_checks(local_cfg, local:)
    assert_equal ["local", ["Test suite", "Sandi"]], [local_cfg["store"], local.index.dig("catalog", "checks")]
    assert_includes local_cfg["checks"], ["bin/test"]
    assert_includes local_cfg["checks"], ["env", "RUBOCOP_CACHE_ROOT=.giraffe/cache", "RUBOCOP_OPTS=--cache false", "bundle", "exec", "sandi"]
  end
end
