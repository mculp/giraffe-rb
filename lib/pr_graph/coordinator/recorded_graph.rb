# frozen_string_literal: true

module PrGraph
  class Coordinator
    # The attempts, edges and artifacts one run has recorded, read within a byte limit so that a listing can afford it
    # for every run. It takes no lock and does not check the event schema. RunState does both, and only its answer can
    # support a transition.
    class RecordedGraph
      def initialize(execution_path, max_bytes:)
        @execution_path, @max_bytes = execution_path, max_bytes
      end

      # An artifact names the attempt that made it. With artifacts read first, a concurrent append cannot leave one
      # naming an attempt the events do not have yet.
      def to_h
        artifacts = File.exist?(artifact_path) ? rows(artifact_path) : []
        events = rows(execution_path)
        projection = ArtifactLog.new.inspect_sequence!(artifacts, execution_events: events, artifact_path: artifact_path)
        EventProjection.new(events).to_h.slice("attempts", "edges").merge(projection.slice("artifacts"))
      end

      private

      attr_reader :execution_path, :max_bytes

      def artifact_path = execution_path.sub(/\.jsonl\z/, ".artifacts.jsonl")

      # A writer may be partway through the last line. The lines before it are still a consistent earlier state.
      def rows(path) = text(path).each_line.select { |line| line.end_with?("\n") }.map { |line| JSON.parse(line) }

      def text(path)
        File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK, binmode: true) do |file|
          raise CoordinatorError, "journal is not a regular file" unless file.stat.file?
          raise CoordinatorError, "journal is larger than #{max_bytes} bytes" if file.size > max_bytes
          file.read
        end
      end
    end
  end
end
