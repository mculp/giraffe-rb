# frozen_string_literal: true

module CoreToolFixture
  private attr_reader :calls, :root

  Invalid = Giraffe::Workflows::Invalid
  BUILD = File.expand_path("../../evals/fixtures/build_fixture.sh", __dir__)
  ALL_SPECS = %w[spec/sorted_spec.rb spec/total_spec.rb spec/vendor_spec.rb].freeze
  SANDI_ARGV = ["env", "RUBOCOP_CACHE_ROOT=.giraffe/cache", "RUBOCOP_OPTS=--cache false", "bundle", "exec", "sandi"].freeze

  # What a gate needs of a run: its state, its configuration and an attempt record to write to.
  class FakeRun
    attr_reader :state, :config, :directory

    def initialize(directory, config:)
      @directory = directory
      @config = config
      @state = {"config" => {"workflow_tools" => JSON.parse(JSON.generate(config.fetch("workflow_tools", {})))},
                "runtime" => {"workflow_progress" => {}}, "answers" => {}}
    end

    def use(nodes)
      steps = nodes.map { |node| node["id"] } + ["VERIFY"]
      state["config"]["workflow_snapshot"] = {"digest" => "plan-digest", "contract" => Giraffe::Workflows::Contract::SIGNATURE,
                                               "nodes" => nodes, "steps" => steps}
    end

    def checkpoint_entry(section, key:, value:) = (state["runtime"][section] ||= {})[key] = value
    def check_cancelled! = nil
  end

  class FakeGit
    def clean!(_worktree) = nil
    def read_only(_worktree) = yield

    def head(worktree)
      out, = Open3.capture2("git", "-C", worktree, "rev-parse", "HEAD")
      out.strip
    end
  end

  Services = Struct.new(:git, :checks)

  def setup
    @root = Dir.mktmpdir("giraffe-tool-fixture-")
  end

  def teardown = FileUtils.remove_entry(root)

  private

  def build(scenario)
    dir = File.join(root, SecureRandom.hex(4), "worktree")
    assert system("bash", BUILD, scenario, dir, out: File::NULL, err: File::NULL), "build_fixture.sh #{scenario} failed"
    dir
  end

  def git(dir, *args)
    out, status = Open3.capture2e("git", "-C", dir, *args)
    assert status.success?, out
    out.strip
  end

  def change_candidate(dir, path:, content:)
    File.write(File.join(dir, path), content)
    git(dir, "add", "-A")
    git(dir, "commit", "-qm", "change #{SecureRandom.hex(2)}")
  end

  # The repository's own configuration, with the interpreter the fixture leaves as `ruby` made absolute.
  def registry(dir)
    data = JSON.parse(File.read(File.join(dir, ".tools", "registry.json")))
    swap = ->(argv) { argv.first == "ruby" ? [RbConfig.ruby, *argv.drop(1)] : argv }
    normalize_registry_commands(data: data, swap: swap)
    data
  end

  def normalize_registry_commands(data:, swap:)
    data["checks"] = data["checks"].map(&swap)
    data["workflow_checks"] = data["workflow_checks"].transform_values(&swap) if data["workflow_checks"]
    data["workflow_tools"] = data["workflow_tools"].transform_values { |tool| tool.merge("argv" => swap.call(tool["argv"])) }
  end

  def variant(dir, name:) = File.write(File.join(dir, ".harness", "selector_variant"), "#{name}\n")

  def start(dir, nodes:, **config)
    run = FakeRun.new(File.dirname(dir), config: registry(dir).merge(config.transform_keys(&:to_s)))
    run.use(nodes)
    run
  end

  def services = Services.new(FakeGit.new, Giraffe::Checks.new({"sandbox_checks" => false, "check_timeout" => 60}))

  def graph(run)
    sha = FakeGit.new.head(File.join(run.directory, "worktree"))
    {"artifacts" => [{"family" => "build_manifest", "status" => "current", "candidate_sha" => sha}], "attempts" => {}, "edges" => []}
  end

  def progress(run) = Giraffe::Workflows::Progress.new(state: run.state, graph: graph(run))
  def gate(run, node:) = Giraffe::Workflows::Gate.new(run: run, services: services, node: node, progress: progress(run)).execute
  def record(run, node:) = run.state.dig("runtime", "workflow_progress", node["id"])

  def selector_node
    {"id" => "w-select", "name" => "Select tests", "kind" => "tool", "tool" => "Selector",
     "inputs" => {"candidate" => {"value" => "fixture"}}, "after" => [], "before" => "VERIFY"}
  end

  def specs_node
    {"id" => "w-specs", "name" => "Run specs", "kind" => "tool", "tool" => "Spec runner",
     "inputs" => {"tests" => {"from" => {"node" => "w-select", "output" => "tests"}}}, "after" => ["w-select"], "before" => "VERIFY"}
  end

  def sandi_node
    {"id" => "w-sandi", "name" => "Sandi", "kind" => "tool", "tool" => "Sandi", "inputs" => {}, "after" => [], "before" => "VERIFY"}
  end

  def selector_run(dir, **config) = start(dir, nodes: [selector_node, specs_node], **config)

  def execute_selector(dir, **config)
    run = selector_run(dir, **config)
    gate(run, node: selector_node)
    run
  end

  def run_selector_chain(dir)
    run = execute_selector(dir)
    gate(run, node: specs_node)
    run
  end

  def library(dir, settings: registry(dir))
    data = Giraffe::Config::DEFAULTS.merge("store" => "local", "repo" => root, "runs_dir" => File.join(root, "runs"),
                                           "github_repo" => "example/app", "spec_command" => ["ruby", "{spec}"]).merge(settings)
    Giraffe::Workflows::Library.new(Giraffe::Config.new(data))
  end

  def form(nodes)
    Giraffe::Workflows::Compiler::BASE.merge("id" => "local", "scope" => "personal", "version" => 0, "name" => "My flow", "nodes" => nodes)
  end

  # ---- the selector example ------------------------------------------------------------------------------------
end
