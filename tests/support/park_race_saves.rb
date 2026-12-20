# frozen_string_literal: true

# Records every save a run makes, in order, so a test can see whether anything is written after a park.
module ParkRaceSaves
  def self.row(saved)
    {status: saved["status"], revision: saved["revision"], elapsed: saved.dig("runtime", "elapsed_seconds").to_f,
     interruptions: saved.dig("runtime", "interruptions") || {}}
  end

  def watched_run(**overrides)
    saves = []
    run = start(**overrides)
    record_saves(run: run, saves: saves)
    [run, saves]
  end

  # Wraps the run's own save so each one appends what it wrote.
  def record_saves(run:, saves:)
    original = run.method(:save!)
    run.define_singleton_method(:save!) { |*args| original.call(*args).tap { |saved| saves << ParkRaceSaves.row(saved) } }
  end

  def parked_index(saves) = saves.rindex { |row| row[:status] == "waiting_for_answers" } || flunk("the run never parked")

  def assert_parked_last(saves)
    assert_equal saves.size - 1, parked_index(saves), "no write may follow the park: #{saves.map { |row| row.values_at(:status, :revision) }}"
  end
end
