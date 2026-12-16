# frozen_string_literal: true

module ObserverRunFixture
  def setup
    @dir = Dir.mktmpdir
    @root = File.join(dir, "runs")
    @config = Giraffe::Config.new(Giraffe::Config::DEFAULTS.merge(
      "repo" => dir, "runs_dir" => root, "github_repo" => "example/app", "store" => "local",
      "checks" => [["true"]], "spec_command" => ["ruby", "{spec}"], "profiles" => {}))
  end

  def teardown = FileUtils.remove_entry(dir)

  private def start
    ticket = {"id" => "DEMO-1", "title" => "A greeting", "description" => "Private ticket details"}
    Giraffe::Run.start(config, ticket: ticket)
  end

  private def read(id = nil, after: nil) = Giraffe::Observer.new(root).read(id, after: after)
  private def files = Dir[File.join(root, "**", "*")].to_h { |f| [f, [File.mtime(f), File.size(f)]] }

  private def store_artifact(run, metadata:, content:)
    run.store.artifact_log.store(Giraffe::LocalStore.sibling(run.path, ".artifacts.jsonl"),
                                 execution_path: run.path, run_id: run.id, session: run.state["session"],
                                 metadata: metadata, content: JSON.generate(content))
  end

  private

  attr_reader :config, :dir, :root
end
