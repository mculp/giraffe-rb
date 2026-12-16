# frozen_string_literal: true

require "fileutils"
require "securerandom"
require_relative "../coordinator/coordinator"
require_relative "state_store"

module PrGraph
  module Cli
    # Writes the active conversation state file when resuming a run from the CLI.
    class CoordinateActivation
      def self.activate(execution_path, events:)
        root = StateStore.root
        raise Coordinator::CoordinatorError, "unsafe state root" if root.empty? || root == "/"
        raise Coordinator::CoordinatorError, "execution path must fit on one line" if execution_path.match?(/[\r\n]/)
        write_active(root, session: events.first.fetch("session"), content: state_content(execution_path, events: events))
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
        File.open(temp, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |file| file.sync = true; file.write(content); file.fsync }
        File.rename(temp, destination)
        destination
      ensure
        File.unlink(temp) if temp && File.file?(temp)
      end

      private_class_method :state_content, :format_lines, :latest_open_attempt, :track_attempt, :write_active, :atomic_write
    end
  end
end
