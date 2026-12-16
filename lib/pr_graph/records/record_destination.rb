# frozen_string_literal: true

require "securerandom"
require "tempfile"
require_relative "record_summary"
require_relative "temper_cli"

module PrGraph
  module Records
    class RecordState
      def initialize(path, context:)
        @path = path
        @data = File.file?(path) ? JSON.parse(File.read(path)) : {"context" => context, "logs" => {}, "artifacts" => {}}
      end

      def context = data["context"]
      def resource = data["resource"]
      def body_sha = data["body_sha"]
      def attached = data.fetch("logs").length + data.fetch("artifacts").length
      def held(item) = data.fetch(item.section)[item.key]

      def set_resource(id)
        data["resource"] = id
      end

      def save_body(sha)
        data["body_sha"] = sha
        save
      end

      def save_attachment(item, id:)
        data.fetch(item.section)[item.key] = {"sha" => item.sha, "id" => id}
        save
      end

      private

      attr_reader :path, :data

      def save = File.write(path, JSON.pretty_generate(data))
    end

    class RecordDestination
      def initialize(cli, state:)
        @cli, @state, @correlation = cli, state, ["--correlation", SecureRandom.uuid]
      end

      def duplicate(run)
        return if state.resource
        rows = temper("resource", "list", "--context", state.context, "--type", "research",
                      "--title-contains", run.fetch("run_id"), "--all", "--with", "open-meta").fetch("rows")
        rows.find { |row| row.dig("open_meta", "pr_graph_run") == run["run_id"] }
      end

      def save_summary(summary, run:)
        body = summary.body
        sha = Digest::SHA256.hexdigest(body)
        publish_summary(body, metadata: summary.metadata, run: run) unless state.resource && state.body_sha == sha
        state.save_body(sha)
      end

      def attach(item)
        return false if item.withheld
        held = state.held(item)
        return false if held && (!item.log? || held["sha"] == item.sha)
        state.save_attachment(item, id: commit(item, held: held))
        true
      end

      private

      attr_reader :cli, :state, :correlation

      def publish_summary(body, metadata:, run:)
        with_file(body) do |path|
          fields = ["--body", "@#{path}", "--open-meta", metadata, *correlation]
          state.resource ? temper("resource", "update", state.resource, *fields) : create(run, fields: fields)
        end
      end

      def create(run, fields:)
        resource = temper("resource", "create", "--type", "research", "--context", state.context,
                          "--title", "pr-graph run #{run['ticket']} #{run['run_id']}", *fields)
        state.set_resource(resource.fetch("id"))
      end

      def commit(item, held:)
        supersedes = item.log? && held ? ["--supersedes", held["id"]] : []
        with_file(JSON.generate(item.content)) do |path|
          temper("data-artifact", "commit", state.resource, "--kind", item.kind, "--intent", item.log? ? "current" : "member",
                 "--precedence", item.precedence.to_s, "--content", "@#{path}", *supersedes, *correlation).fetch("artifact_id")
        end
      end

      def temper(*args)
        cli.call(*args)
      rescue TemperCli::Failed => error
        raise TemperCli::Error, "temper #{args.first(2).join(' ')} failed: #{error.message}"
      end

      def with_file(text)
        Tempfile.create("pr-graph-record") do |handle|
          handle.write(text)
          handle.flush
          yield handle.path
        end
      end
    end

    class RecordPublication
      def initialize(source, state:, destination:)
        @source, @state, @destination = source, state, destination
      end

      def record(failures, attachments:)
        write(failures, attachments: attachments)
      rescue TemperCli::Error => error
        failure(error)
      end

      private

      attr_reader :source, :state, :destination

      def write(failures, attachments:)
        prior = destination.duplicate(source.start)
        return {"skipped" => "#{state.context} already holds a record of this run (#{prior['id']}) with no local record state"} if prior

        destination.save_summary(RecordSummary.new(source, failures: failures, attachments: attachments), run: source.start)
        committed = attachments.count { |item| destination.attach(item) }
        report(committed, withheld: attachments.select(&:withheld).map(&:withholding))
      end

      def report(committed, withheld:)
        suffix = withheld.empty? ? "" : ", #{withheld.length} withheld (#{withheld.map { |item| item['record'] }.join(', ')})"
        {"context" => state.context, "resource" => state.resource, "committed" => committed, "attached" => state.attached,
         "withheld" => withheld, "summary" => "Run record: #{state.resource} in #{state.context}, #{state.attached} data artifacts#{suffix}."}
      end

      def failure(error)
        retry_note = " Rerunning resumes it." if state.resource
        {"failed" => error.message, "context" => state.context, "resource" => state.resource,
         "summary" => "Run record failed: #{error.message}.#{retry_note}"}
      end
    end
  end
end
