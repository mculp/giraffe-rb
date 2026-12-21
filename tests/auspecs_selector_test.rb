# frozen_string_literal: true

require "minitest/autorun"
require_relative "../lib/giraffe/auspecs/request"
require_relative "../lib/giraffe/auspecs/selector"
require_relative "support/auspecs_fixture"

module AuspecsSelection
  include AuspecsFixture

  private

  def choose(command: Giraffe::Command.new, **options)
    request = Giraffe::Auspecs::Request.build(root: tree, config: audit, base: "HEAD~1", **options)
    Giraffe::Auspecs::Selector.new(request, command: command).call
  end

  def judge(plan) = choose(planner: ["auspecs"], command: canned(plan))

  def with_env(name, value:)
    before = ENV.fetch(name, nil)
    ENV[name] = value
    yield
  ensure
    ENV[name] = before
  end

  def assert_full(code, result:)
    assert_predicate result, :fallback?, code
    assert_empty result.tests, code
    assert_match(/\A#{code}: \S/, result.reason)
  end

  def assert_plan_refused(code, plan:)
    assert_full(code, result: judge(plan))
  end
end

class AuspecsSelectorTest < Minitest::Test
  include AuspecsSelection

  def test_a_valid_plan_selects_every_chosen_path_with_its_reason
    install_plan(plan)
    result = choose
    refute_predicate result, :fallback?
    assert_equal [{"path" => TESTS[0], "reason" => "import lib/cart.rb via test/cart_test.rb -> lib/cart.rb"},
                  {"path" => TESTS[1], "reason" => "always run"}], result.tests
  end

  def test_the_planner_is_pinned_to_resolved_commits
    install_plan(plan)
    choose
    assert_equal ["--root", tree, "--config", audit, "--base", base, "--at", head, "--json"], planner_arguments
  end

  def test_a_root_below_the_top_of_the_checkout_plans_for_the_whole_checkout
    install_plan(plan)
    assert_equal TESTS.first(2), choose(root: File.join(tree, "test")).paths
  end

  def test_the_former_command_name_is_used_when_it_is_the_one_installed
    skip "auspecs is installed here" if search_path.split(File::PATH_SEPARATOR).any? { |dir| File.exist?(File.join(dir, "auspecs")) }
    install_plan(plan, name: "auspex")
    assert_equal TESTS.first(2), choose.paths
  end

  def test_the_current_command_name_wins_over_the_former_one
    install("auspex", body: "exit 9")
    install_plan(plan)
    assert_equal TESTS.first(2), choose.paths
  end

  def test_an_explicit_command_replaces_the_search
    install("auspecs", body: "exit 9")
    install_plan(plan, name: "pinned")
    assert_equal TESTS.first(2), choose(planner: ["/bin/sh", File.join(bin, "pinned")]).paths
  end

  def test_checks_that_share_a_file_become_one_row_with_both_reasons
    write_audit("checks" => [*AUDIT["checks"], {"id" => "cart-slow", "path" => TESTS[0]}])
    twin = CART.merge("id" => "cart-slow", "reasons" => [{"code" => "read-rule", "path" => "data.json", "detail" => "*.json"}])
    install_plan(plan(totalChecks: 4, selectedChecks: [CART, twin, SMOKE]))
    assert_equal TESTS.first(2), choose.paths
    assert_match(/\Aimport .*; read rule data.json \(\*\.json\)\z/, choose.tests.first["reason"])
  end

  def test_the_planner_does_not_see_the_callers_credentials
    install("auspecs", body: "echo \"saw=$GIRAFFE_AUSPECS_TOKEN.\" >&2; exit 1")
    with_env("GIRAFFE_AUSPECS_TOKEN", value: "do-not-share") { assert_match(/saw=\.\z/, choose.reason) }
  end

  def test_a_long_reason_is_shortened_to_what_a_selection_accepts
    install_plan(plan(selectedChecks: [CART.merge("reasons" => [{"code" => "import", "path" => "a" * 400}]), SMOKE]))
    assert_equal 300, choose.tests.first["reason"].size
  end
end

class AuspecsPlannerFallbackTest < Minitest::Test
  include AuspecsSelection

  def test_a_missing_explicit_command
    assert_full("planner_unavailable", result: choose(planner: [File.join(bin, "absent")]))
  end

  def test_no_command_on_the_path
    ENV["PATH"] = bin
    planner = Giraffe::Auspecs::Planner.new([], timeout: 5, command: Giraffe::Command.new)
    error = assert_raises(Giraffe::Auspecs::Fallback) { planner.call([], cwd: tree) }
    assert_match(/\Aplanner_unavailable: /, error.message)
  end

  def test_a_nonzero_exit_even_with_a_usable_plan_and_without_naming_the_checkout
    install("auspecs", body: "echo '#{JSON.generate(plan)}'; echo \"auspecs: cannot read $PWD/x\" >&2; exit 3")
    assert_equal "planner_failed: exit 3 auspecs: cannot read ./x", choose.reason
  end

  def test_a_timeout_ends_the_planner
    install("auspecs", body: "echo $$ > \"$here/pid\"; exec sleep 30")
    assert_full("planner_limit", result: choose(timeout: 1))
    assert_raises(Errno::ESRCH) { Process.kill(0, Integer(File.read(File.join(bin, "pid")))) }
  end

  def test_node_overrides_the_test_runner_would_inherit
    %w[NODE_OPTIONS NODE_PATH].each do |name|
      with_env(name, value: "x") { assert_full("node_overrides", result: judge(plan)) }
    end
  end

  def test_node_variables_that_do_not_change_what_a_test_loads
    with_env("NODE_ENV", value: "test") { refute_predicate judge(plan), :fallback? }
    with_env("NODE_OPTIONS", value: "") { refute_predicate judge(plan), :fallback? }
  end

  def test_an_unknown_base
    assert_full("refs_unresolved", result: choose(base: "no-such-ref"))
  end

  def test_a_root_outside_git
    assert_full("refs_unresolved", result: choose(root: bin))
  end

  def test_a_candidate_that_is_not_checked_out
    install_plan(plan)
    assert_full("candidate_stale", result: choose(candidate: "HEAD~1"))
  end

  def test_an_unusable_audit
    [[], {}, {"checks" => []}, {"checks" => [{"id" => "cart"}]}, {"checks" => [CART, CART]}].each do |document|
      write_audit(document)
      assert_full("audit_invalid", result: choose)
    end
  end

  def test_a_missing_audit
    assert_full("audit_invalid", result: choose(config: "absent.json"))
  end

  def test_an_unforeseen_error_still_answers_with_the_full_suite
    broken = Object.new.tap { |command| command.define_singleton_method(:capture) { |*, **| raise "broken" } }
    request = Giraffe::Auspecs::Request.build(root: tree, config: audit)
    assert_full("adapter_error", result: Giraffe::Auspecs::Selector.new(request, command: broken).call)
  end
end

class AuspecsAuditTrustTest < Minitest::Test
  include AuspecsSelection

  INSIDE = "auspex.json"

  def test_an_audit_the_candidate_left_alone
    commit_audit(AUDIT)
    commit("candidate")
    assert_equal TESTS.first(2), choose_inside.paths
  end

  def test_an_audit_the_candidate_changed
    commit_audit(AUDIT)
    commit_audit("checks" => AUDIT["checks"].map { |check| check.except("always") })
    assert_full("audit_changed", result: choose_inside)
  end

  def test_an_audit_the_base_does_not_hold
    File.write(File.join(tree, INSIDE), JSON.generate(AUDIT))
    assert_full("audit_changed", result: choose_inside)
  end

  def test_a_link_in_the_checkout_to_an_audit_elsewhere
    File.symlink(audit, File.join(tree, INSIDE))
    assert_full("audit_changed", result: choose_inside)
  end

  def test_a_link_from_elsewhere_through_a_link_in_the_checkout
    File.symlink(audit, File.join(tree, INSIDE))
    link = File.join(home, "link.json").tap { |path| File.symlink(File.join(tree, INSIDE), path) }
    assert_full("audit_linked", result: choose_inside(config: link))
  end

  def test_a_linked_directory_that_leads_through_the_checkout
    File.symlink(home, File.join(tree, "linked"))
    File.symlink(File.join(tree, "linked"), File.join(home, "outer"))
    assert_full("audit_linked", result: choose_inside(config: File.join(home, "outer", "audit.json")))
  end

  private

  def commit_audit(document)
    File.write(File.join(tree, INSIDE), JSON.generate(document))
    commit("audit")
  end

  def choose_inside(config: INSIDE)
    install_plan(plan)
    choose(config: config)
  end
end

class AuspecsPlanFallbackTest < Minitest::Test
  include AuspecsSelection

  def test_output_that_is_not_a_plan
    ["", "Plan: 2/3 checks", "[]", "null", "{\"version\": 1", "{\"version\": 1}"].each { |text| assert_refused_text(text) }
  end

  def test_an_unsupported_version
    [2, 0, "1", 1.0, nil].each { |version| assert_plan_refused("plan_unsupported", plan: plan(version: version)) }
  end

  def test_mistyped_fields
    {refs: nil, mode: 1, totalChecks: "3", fallback: nil, selectedChecks: {}}.each do |field, value|
      assert_plan_refused("plan_malformed", plan: plan(field => value))
    end
  end

  def test_a_selected_check_without_a_reason
    [CART.except("reasons"), CART.merge("reasons" => []), CART.merge("reasons" => [{}]), CART.except("path"), "cart"].each do |row|
      assert_plan_refused("plan_malformed", plan: plan(selectedChecks: [row, SMOKE]))
    end
  end

  def test_a_full_plan_reports_why_the_planner_chose_it
    full = plan(mode: "full", fallback: [{"code" => "lockfile", "path" => "Gemfile.lock"}, {"code" => "rename"}])
    assert_equal "plan_full: the planner chose the full suite (lockfile, rename)", judge(full).reason
  end

  def test_an_unknown_mode = assert_plan_refused("plan_unsupported", plan: plan(mode: "partial"))

  def test_a_narrowed_plan_that_also_lists_fallback_causes
    [{"code" => "rename"}, {}, nil, false].each { |cause| assert_plan_refused("plan_malformed", plan: plan(fallback: [cause])) }
  end

  def test_a_plan_for_another_base
    [head, nil, "HEAD~1", base[0, 12]].each { |ref| assert_plan_refused("base_mismatch", plan: plan(refs: pinned(base: ref))) }
  end

  def test_a_plan_for_another_candidate
    [base, nil, "HEAD"].each { |ref| assert_plan_refused("candidate_mismatch", plan: plan(refs: pinned(head: ref))) }
  end

  def test_a_plan_made_from_the_worktree_instead_of_a_commit
    assert_plan_refused("candidate_mismatch", plan: plan(refs: pinned(mode: "worktree")))
  end

  private

  def assert_refused_text(text) = assert_plan_refused("plan_(malformed|unsupported)", plan: text)
end

class AuspecsInventoryFallbackTest < Minitest::Test
  include AuspecsSelection

  UNSAFE = ["../etc/passwd", "/etc/passwd", "test/../../outside_test.rb", "~/a_test.rb", "-r/tmp/a.rb", "test/a;id_test.rb",
            "test/$(id)_test.rb", "test/a b_test.rb", "test/a\nb_test.rb", ".git/config", "test", "test/absent_test.rb", ""].freeze

  def test_a_plan_that_counts_a_different_inventory
    [0, 2, 4].each { |total| assert_plan_refused("inventory_mismatch", plan: plan(totalChecks: total)) }
  end

  def test_a_selected_check_the_audit_does_not_list
    [CART.merge("id" => "other"), CART.merge("path" => TESTS[2])].each do |row|
      assert_plan_refused("inventory_mismatch", plan: plan(selectedChecks: [row, SMOKE]))
    end
  end

  def test_a_check_selected_twice
    assert_plan_refused("inventory_mismatch", plan: plan(selectedChecks: [CART, CART, SMOKE]))
  end

  def test_an_empty_selection = assert_plan_refused("selection_empty", plan: plan(selectedChecks: []))

  def test_a_plan_that_drops_an_always_run_check
    assert_equal "required_missing: the plan leaves out always-run smoke", judge(plan(selectedChecks: [CART])).reason
  end

  def test_unsafe_paths_even_when_the_audit_lists_them
    UNSAFE.each { |path| assert_unsafe(path) }
  end

  def test_a_symlink_that_leaves_the_worktree
    File.symlink(audit, File.join(tree, "test/linked_test.rb"))
    assert_unsafe("test/linked_test.rb")
  end

  def test_more_paths_than_a_selection_may_hold
    rows = Array.new(501) { |n| CART.merge("id" => "t#{n}", "path" => "test/t#{n}_test.rb") }
    write_audit("checks" => rows)
    assert_plan_refused("selection_too_large", plan: plan(totalChecks: 501, selectedChecks: rows))
  end

  private

  def assert_unsafe(path)
    row = CART.merge("path" => path)
    write_audit("checks" => [row])
    assert_plan_refused("selection_unsafe", plan: plan(totalChecks: 1, selectedChecks: [row]))
  end
end
