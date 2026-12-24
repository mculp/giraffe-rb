# frozen_string_literal: true

require "fileutils"
require "securerandom"

module PrGraph
  class HydrationStage
    # The event log goes last so that a partial move never looks like a run.
    PLACEMENT = %w[.artifacts .coordinator tool_outputs .artifacts.jsonl .failures.jsonl .calls.jsonl .jsonl].freeze
    TARGETS = %w[.jsonl .artifacts.jsonl .failures.jsonl .calls.jsonl .artifacts .coordinator tool_outputs].freeze

    attr_reader :basename

    def initialize(path)
      expanded = File.expand_path(path)
      raise Store::Error, "#{expanded} must end in .jsonl" unless expanded.end_with?(".jsonl")
      @directory = File.dirname(expanded)
      @basename = File.basename(expanded, ".jsonl")
      @staging = File.join(directory, ".#{basename}.hydrate-#{SecureRandom.hex(4)}")
    end

    def hydrate(records, &validate)
      check_targets!
      snapshot = HydrationRecords.new(records, basename: basename).read
      install(snapshot, &validate)
      snapshot.counts
    end

    def check_targets!
      occupied = TARGETS.map { |suffix| in_directory(suffix) }.find { |target| File.exist?(target) }
      raise Store::Error, "#{occupied} already exists" if occupied
    end

    def install(snapshot)
      with_staging do
        write_snapshot(snapshot)
        yield in_stage(".jsonl")
        place
      end
    end

    private

    attr_reader :directory, :staging

    def with_staging
      FileUtils.mkdir_p(directory, mode: 0o700)
      Dir.mkdir(staging, 0o700)
      yield
    ensure
      FileUtils.rm_rf(staging)
    end

    def write_snapshot(snapshot)
      write_journals(snapshot)
      snapshot.blobs.each { |ref, bytes| write_file(blob_target(ref), bytes: bytes) }
      snapshot.manifests.each { |name, text| write_file(manifest_target(name), bytes: text) }
      snapshot.tool_outputs.each { |name, text| write_file(tool_output_target(name), bytes: text) }
    end

    # The logs of a run whose workflow added nodes are only valid beside its pinned plan. The checkpoint stands in for the
    # state journal while they are checked, and stays behind in the staging directory.
    def write_journals(snapshot)
      journals = snapshot.journals.merge(".calls.jsonl" => snapshot.calls, ".state.jsonl" => [snapshot.state].compact)
      journals.each { |suffix, rows| write_rows(in_stage(suffix), rows: rows) if rows.any? }
    end

    def blob_target(ref)
      target = File.expand_path(File.join(staging, ref))
      raise Store::Error, "artifact path #{ref} leaves the staging directory" unless target.start_with?("#{staging}/")
      target
    end

    def manifest_target(name) = safe_target(in_stage(".coordinator"), name: name, label: "manifest")

    def tool_output_target(name)
      raise Store::Error, "tool output name #{name.inspect} is unusable" unless name.is_a?(String) && name.match?(Store::TOOL_OUTPUT_NAME)
      safe_target(File.join(staging, "tool_outputs"), name: name, label: "tool output")
    end

    def safe_target(dir, name:, label:)
      target = File.expand_path(File.join(dir, name))
      raise Store::Error, "#{label} path #{name} leaves the staging directory" unless target.start_with?("#{dir}/")
      target
    end

    def write_rows(path, rows:)
      write_file(path, bytes: rows.map { |event| "#{JSON.generate(event)}\n" }.join)
    end

    def write_file(path, bytes:)
      FileUtils.mkdir_p(File.dirname(path), mode: 0o700)
      File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |file| persist(file, bytes: bytes) }
    end

    def persist(file, bytes:)
      file.write(bytes)
      file.flush
      file.fsync
    end

    def place
      moved = []
      PLACEMENT.each { |suffix| moved << move(suffix) if File.exist?(in_stage(suffix)) }
    rescue SystemCallError => error
      moved.each { |target| FileUtils.rm_rf(target) }
      raise Store::Error, "could not place the hydrated run: #{error.message}"
    end

    def move(suffix)
      target = in_directory(suffix)
      File.rename(in_stage(suffix), target)
      target
    end

    def in_stage(suffix) = suffix.start_with?(".") ? File.join(staging, "#{basename}#{suffix}") : File.join(staging, suffix)
    def in_directory(suffix) = suffix.start_with?(".") ? File.join(directory, "#{basename}#{suffix}") : File.join(directory, suffix)
  end
end
