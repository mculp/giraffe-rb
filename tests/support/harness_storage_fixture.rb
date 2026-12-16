# frozen_string_literal: true

module HarnessStorageFixture
  include HarnessConstants
  include HarnessDoubles

  # The run's copy in Temper, read the way a restore reads it.
  private def remote_of(run)
    @remote_waits = []
    @remote_backend = Giraffe::Backends.reader({"context" => "+test/runs"}, run_id: run.id, ticket: ticket["id"],
                                                                            sleeper: ->(delay) { remote_waits << delay })
    PrGraph::Store.new(backend: remote_backend, run_id: run.id)
  end

  private def sqlite_path = File.join(tmp, "runs.sqlite3")

  # The events a run's event-log records hold, in the order they were committed.
  private def sqlite_events(path, id:)
    sqlite_select(path, sql: "SELECT content FROM records WHERE run_id = ? AND kind = ? ORDER BY id", binds: [id, PrGraph::Shapes::EVENT_LOG])
      .flat_map { |row| JSON.parse(row.first).fetch("events") }
  end

  # The database is out of reach for the block, as when its disk is away, and back afterwards.
  private def during_sqlite_outage(path)
    away = "#{path}.away"
    obstruct_sqlite_path(path, away: away)
    yield
  ensure
    restore_sqlite_path(path, away: away)
  end

  private def obstruct_sqlite_path(path, away:)
    File.rename(path, away)
    Dir.mkdir(path)
  end

  private def restore_sqlite_path(path, away:)
    return unless File.exist?(away)
    Dir.rmdir(path) if File.directory?(path)
    File.rename(away, path)
  end

  private def sqlite_settings(path) = {"backend" => "sqlite", "database" => path}

  private def sqlite_mirror(path, id:) = Giraffe::Backends.mirror(sqlite_settings(path), run_id: id, ticket: ticket["id"])

  # Rows read straight from the file, the way a person with the sqlite3 gem would.
  private def sqlite_select(path, sql:, binds: [])
    require "sqlite3"
    database = SQLite3::Database.new(path, readonly: true)
    database.execute(sql, binds)
  ensure
    database&.close
  end

  private def sqlite_exec(path, sql:, binds: [])
    require "sqlite3"
    database = SQLite3::Database.new(path)
    database.execute(sql, binds)
  ensure
    database&.close
  end

  private def temper_calls = File.exist?(ENV["FAKE_TEMPER_LOG"]) ? File.readlines(ENV["FAKE_TEMPER_LOG"]).length : 0

  private def held_artifacts = JSON.parse(File.read(ENV["FAKE_TEMPER_CONTEXT"])).fetch("artifacts")

  private def artifact_digests(path)
    File.readlines(Giraffe::LocalStore.sibling(path, ".artifacts.jsonl")).map { |line| JSON.parse(line) }
      .select { |row| row["e"] == "artifact" }.to_h { |row| [row["artifact_id"], row["content_sha256"]] }
  end

  private def integrities(node)
    case node
    when Hash then node.flat_map { |key, inner| key == "integrity" && inner.is_a?(Hash) ? [inner] : integrities(inner) }
    when Array then node.flat_map { |inner| integrities(inner) }
    else []
    end
  end

  private def read_run(root, id:) = Giraffe::Observer.new(root).read(id).fetch("run")
end
