# frozen_string_literal: true

module HarnessPublicationFixture
  include HarnessConstants
  include HarnessDoubles

  private def crash_at_publish_checkpoint(run)
    checkpoint = run.method(:checkpoint)
    run.define_singleton_method(:checkpoint) do |key, value:, &block|
      raise Crash if key == "last_step" && value == "PUBLISH"
      checkpoint.call(key, value: value, &block)
    end
  end

  # A GitHub whose publication comes back changed by the block.
  private def github_answering(&change)
    FakeGitHub.new(changes: change)
  end

  private def assert_unconfirmed_publication(run)
    before, data, detail = publication_assert_publication(run)
    status = assert_run_id(detail: detail, data: data, run: run)
    assert_detail(status: status, detail: detail)
    publication_assert_before(before: before, run: run, detail: detail)
  end

  private def publication_assert_publication(run)
    before = File.binread(run.path)
    data = Giraffe::Control.new(run.config).call("action" => "observe", "id" => run.id)
    detail = data.fetch("run")
    assert_nil detail["publication"]
    [before, data, detail]
  end

  private def assert_run_id(detail:, data:, run:)
    assert_equal "unconfirmed", detail["status"]
    assert_empty detail["actions"]
    assert_equal "unconfirmed", data["runs"].find { |row| row["run_id"] == run.id }["status"]
    status = cli("status", run.path)
  end

  private def assert_detail(status:, detail:)
    assert_equal "unconfirmed", status["status"]
    [status.fetch("graph"), detail].each do |graph|
      assert_equal "unconfirmed", graph["status"]
      refute_equal "completed", graph["nodes"].find { |n| n["id"] == "PUBLISH" }["status"]
    end
  end

  private def publication_assert_before(before:, run:, detail:)
    assert_equal before, File.binread(run.path)
    detail
  end

  private def assert_unpublished(run)
    observed = cli("observe", run.id, "--runs-dir", run.config["runs_dir"]).fetch("run")
    assert_equal "paused", observed["status"]
    assert_nil observed["publication"]
    refute observed["events"].any? { |row| row["e"] == "publish" }
    refute_equal "completed", observed["nodes"].find { |node| node["id"] == "PUBLISH" }["status"]
  end
end
