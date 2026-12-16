# frozen_string_literal: true

require "json"
require "securerandom"
require_relative "../logs/artifact_log"
require_relative "../coordinator/coordinator"
require_relative "state_store"

module PrGraph
  module Cli
    class Artifacts
      USAGE = <<~USAGE
        Usage:
          artifacts.rb put <session> <metadata-json|-> <content-file|->
          artifacts.rb replace <session> <stale-artifact-id> <metadata-json|-> <content-file|-> <reason>
          artifacts.rb link <session> <supersedes|invalidates> <from-id> <to-id> <reason>  # contract fixtures only
          artifacts.rb validate <artifacts.jsonl> <events.jsonl>
          artifacts.rb replay <artifacts.jsonl> <events.jsonl> [required-outcomes-json]
      USAGE

      def self.call(argv) = new(argv.dup).call

      def initialize(argv)
        @argv = argv
        @log = ArtifactLog.new
      end

      def call
        dispatch(argv.shift || usage!)
      rescue JSON::ParserError => error
        abort_with("ERROR: invalid artifact JSON: #{error.message}")
      rescue ContractError, Errno::ENOENT, Errno::EACCES, Errno::EEXIST, Errno::ENOTDIR => error
        abort_with("ERROR: #{error.message}")
      end

      private

      attr_reader :argv, :log

      def dispatch(command)
        return put_artifact(replace: false) if command == "put"
        return put_artifact(replace: true) if command == "replace"
        return link_artifact if command == "link"
        return validate_log if command == "validate"
        command == "replay" ? replay_log : usage!
      end

      def put_artifact(replace:)
        args = take_args(replace ? 5 : 3)
        session, stale, meta_src, content_src, reason = replace ? args : [args[0], nil, args[1], args[2], nil]
        metadata, content = read_artifact_inputs(meta_src, content_src: content_src)
        result = coordinator_for(session).put_artifact(metadata, content: content, replaces: stale, reason: reason)
        puts JSON.generate(result)
      end

      def link_artifact
        session, relation, from_id, to_id, reason = take_args(5)
        raise ContractError, "artifact lifecycle links are protected; use scripts/coordinate.rb" unless ENV["PR_GRAPH_ALLOW_RAW_ARTIFACT_LINKS"] == "1"
        payload = {"e" => "link", "link_id" => SecureRandom.uuid, "relation" => relation,
                   "from_artifact_id" => from_id, "to_artifact_id" => to_id, "reason" => reason}
        emit_link(StateStore.read_active(session), session: session, payload: payload)
      end

      def emit_link(state, session:, payload:)
        events_path = state.fetch("events")
        event = log.emit(artifact_path(events_path), execution_path: events_path, run_id: state.fetch("run_id"),
                         session: session, payload: payload)
        puts JSON.generate(event)
      end

      def validate_log
        artifacts, execution = take_args(2)
        projection = log.validate_file!(artifacts, execution_path: execution)
        puts "valid pr-graph artifact v#{log.version} log: #{projection['last_seq']} event(s)"
      end

      def replay_log
        artifacts, execution = argv.shift, argv.shift
        usage! unless artifacts && execution && argv.size <= 1
        outcomes = argv.empty? ? [] : JSON.parse(argv.shift)
        puts JSON.pretty_generate(log.validate_sequence!(log.read(artifacts, allow_empty: true), execution_events: EventLog.new.validate_file!(execution),
                                                         artifact_path: artifacts, required_outcomes: outcomes))
      end

      def read_artifact_inputs(meta_src, content_src:)
        raise ContractError, "metadata and content cannot both read from stdin" if meta_src == "-" && content_src == "-"
        metadata = JSON.parse(meta_src == "-" ? $stdin.read : meta_src)
        content = content_src == "-" ? $stdin.read : File.binread(content_src)
        [metadata, content]
      end

      def coordinator_for(session)
        state = StateStore.read_active(session)
        Coordinator.new(execution_path: state.fetch("events"), run_id: state.fetch("run_id"), session: session)
      end

      def artifact_path(execution_path)
        raise ContractError, "execution log path must end in .jsonl" unless execution_path.end_with?(".jsonl")
        execution_path.sub(/\.jsonl\z/, ".artifacts.jsonl")
      end

      def take_args(count)
        usage! unless argv.size == count
        argv.shift(count)
      end

      def usage!
        warn USAGE
        exit 1
      end

      def abort_with(message)
        warn message
        exit 1
      end
    end
  end
end
