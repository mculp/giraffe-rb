# frozen_string_literal: true

require "fileutils"
require "json"
require "securerandom"
require_relative "../coordinator/coordinator"
require_relative "state_store"

module PrGraph
  module Cli
    class CoordinateActivation
      def self.activate(execution_path, events:)
        root = StateStore.root
        raise Coordinator::CoordinatorError, "unsafe state root" if root.empty? || root == "/"
        raise Coordinator::CoordinatorError, "execution path must fit on one line" if execution_path.match?(/[\r\n]/)
        write_active(root, session: events.first.fetch("session"), content: state_content(execution_path, events: events))
      end

      def self.read_json_file(path, label:)
        return nil unless path
        JSON.parse(File.read(path))
      rescue JSON::ParserError => error
        raise Coordinator::CoordinatorError, "invalid #{label} JSON: #{error.message}"
      end

      def self.wake_transition(kind, state:, wake_id:)
        Coordinator::WakeTransition.new(kind: kind, state: state, wake_id: wake_id)
      end

      def self.completion_request(options)
        publication = Coordinator::Publication.new(pr: options[:pr], candidate_sha: options[:candidate_sha])
        disposition = read_json_file(options[:disposition_path], label: "outcome disposition")
        Coordinator::Completion.new(findings: options.fetch(:findings, 0), publication: publication,
                                    disposition: disposition, cancel_live_wakes: options.fetch(:cancel_live_wakes, false))
      end

      def self.failure_request(options)
        Coordinator::Failure.new(reason: options.fetch(:reason), findings: options.fetch(:findings, 1),
                                 failure_id: options.fetch(:failure_id), revision: options.fetch(:revision))
      end

      def self.replacement_request(stale, replacement:, reason:)
        Coordinator::Replacement.new(stale: stale, replacement: replacement, reason: reason)
      end

      def self.state_content(execution_path, events:)
        active = latest_open_attempt(events)
        node = active ? active.fetch("node") : "ORCHESTRATOR"
        fields = {ticket: events.first.fetch("ticket").to_s.gsub(/[\r\n]/, " "), node: node,
                  label: active ? active.fetch("label", "pg-#{node}") : "main"}
        format_lines(execution_path, first: events.first, fields: fields)
      end

      def self.format_lines(execution_path, first:, fields:)
        ["events=#{execution_path}", "run_id=#{first.fetch('run_id')}", "ticket=#{fields[:ticket]}",
         "session=#{first.fetch('session')}", "node=#{fields[:node]}", "label=#{fields[:label]}"].join("\n") + "\n"
      end

      def self.latest_open_attempt(events)
        open = events.each_with_object({}) { |event, map| track_attempt(event, into: map) }
        open.values.max_by { |event| event.fetch("seq") }
      end

      def self.track_attempt(event, into:)
        return unless event["e"] == "node"
        return into[event["attempt_id"]] = event if event["phase"] == "start"
        into.delete(event["attempt_id"]) if event["phase"] == "done"
      end

      def self.write_active(root, session:, content:)
        directory = File.join(root, "active")
        FileUtils.mkdir_p(directory, mode: 0o700)
        atomic_write(File.join(directory, session), temp: File.join(directory, ".state.#{Process.pid}.#{SecureRandom.uuid}"), content: content)
      end

      def self.atomic_write(destination, temp:, content:)
        File.open(temp, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |file| sync_file(file, content: content) }
        File.rename(temp, destination)
        destination
      ensure
        File.unlink(temp) if temp && File.file?(temp)
      end

      def self.sync_file(file, content:)
        file.write(content)
        file.flush
        file.fsync
      end
    end
  end
end
