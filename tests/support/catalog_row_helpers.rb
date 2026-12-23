# frozen_string_literal: true

# Real project, child and damaged runs for tests that read catalog rows. Include after ObserverRunFixture.
module CatalogRowHelpers
  private

  def row_of(run) = read["runs"].find { |row| row["run_id"] == run.id }
  def cli_row(run) = Giraffe::Runs.new({runs_dir: root}).call.rows.find { |row| row.run_id == run.id }.to_h
  def call(state, charge:) = {"role" => "build", "state" => state, "charge" => charge}
  def preset(mode) = config.pinned(Giraffe::Workflows::Library.new(config).resolve("giraffe-project-#{mode}"))

  def project(mode, issues: [])
    run = Giraffe::Run.start(preset(mode), ticket: {"id" => "P1", "title" => "Checkout"}, kind: "project")
    graph = {"issues" => issues.map { |id| {"id" => id, "title" => id} }}
    Giraffe::Project::PinnedSnapshot.pin(run, graph: graph) unless issues.empty?
    run
  end

  def launch(parent, node:, status:)
    child = Giraffe::Run.start(parent.config, ticket: {"id" => node, "title" => "Part"}, kind: "issue", parent_run_id: parent.id)
    child.update(status: status)
    parent.update(children: parent.state["children"].merge(node => {"child_run_id" => child.id}))
    child
  end

  def rewrite(run, **changes) = write_state(run, text: JSON.generate(run.state.merge(changes)))
  def write_state(run, text:) = File.write(File.join(run.directory, "run.state.jsonl"), "#{text}\n")
end
