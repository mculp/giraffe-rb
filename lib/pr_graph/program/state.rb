# frozen_string_literal: true

require "open3"

module PrGraph
  module Programs
    class State
      Sources = Data.define(:journal, :questions, :runs, :pr_adapter)

      def initialize(plan, sources:, now:)
        @plan, @sources, @now = plan, sources, now
      end

      def states
        @states ||= plan.fetch("tickets").each_with_object({}) do |ticket, derived|
          derived[ticket["id"]] = derive(ticket, parents: derived)
        end
      end

      private

      attr_reader :plan, :sources, :now

      def derive(ticket, parents:)
        return {"state" => "excluded", "detail" => ticket["reason"]} if ticket["status"] == "excluded"
        history = ChildHistory.new(sources.journal.launches(ticket["id"]), id: ticket["id"], runs: sources.runs)
        observed(ticket, parents: parents, history: history)
      end

      def observed(ticket, parents:, history:)
        result = history.references
        live = attach_pr(result)
        return result.merge("state" => "merged", "sha" => live["headRefOid"]).except("live") if live && live["state"] == "MERGED"
        status = history.last ? launched(ticket, history: history) : unlaunched(ticket, parents: parents)
        result.merge(status)
      end

      def attach_pr(result)
        return unless result["pr"]
        result["live"] = sources.pr_adapter.call(plan["github_repo"], result["pr"])
      end

      def unlaunched(ticket, parents:)
        dependencies = ticket["blocked_by"].to_h { |id| [id, parents.fetch(id)["state"]] }
        blocker = dependencies.find { |_, state| %w[excluded parked blocked lost].include?(state) }
        return {"state" => "blocked", "detail" => "#{blocker.first} is #{blocker.last}"} if blocker
        ready = dependencies.values.all? { |state| %w[published done merged].include?(state) } && dependencies.values.count { |state| state != "merged" } <= 1
        {"state" => ready ? "ready" : "waiting", "detail" => nil}
      end

      def launched(ticket, history:)
        run = history.current
        return missing_run(history) unless run
        return {"state" => "parked", "detail" => run["stop"], "sha" => run["sha"]} if run["stop"]
        return {"state" => "done", "sha" => run["sha"]} if run["done"]
        active_run(run, question: waiting_question(ticket["id"], since: history.launched_at))
      end

      def missing_run(history)
        return {"state" => "launching", "detail" => nil} if now.call - history.launched_at < Program::LAUNCH_GRACE
        {"state" => history.relaunches.zero? ? "lost" : "parked", "detail" => "no run started after launch"}
      end

      def active_run(run, question:)
        state = run["pr"] ? "published" : "building"
        return {"state" => state, "sha" => run["sha"], "detail" => "waiting on #{question['question_id']}"} if question
        state = "stalled" if now.call - run["last_ts"] > Program::STALL_AFTER
        {"state" => state, "sha" => run["sha"]}
      end

      def waiting_question(id, since:)
        sources.questions.open.reverse.find { |event| event["ticket"] == id && Time.parse(event["at"]) >= since }
      end
    end

    class ChildHistory
      def initialize(launches, id:, runs:)
        @launches, @id, @runs = launches, id, runs
      end

      def last = launches.last
      def launched_at = Time.parse(last.fetch("at"))
      def current = @current ||= last && run_for(last)
      def relaunches = launches.count { |item| item["kind"] == "relaunch" }

      def references
        {"relaunches" => relaunches, "base_ref" => last&.dig("base_ref"), "base_sha" => last&.dig("base_sha"),
         "last_kind" => last&.dig("kind"), "pr" => (current || prior)&.dig("pr")}
      end

      private

      attr_reader :launches, :id, :runs

      def prior = launches.reverse_each.lazy.map { |item| run_for(item) }.find(&:itself)
      def run_for(item) = runs.latest(id, since: Time.parse(item["at"]) - 60)
    end

    class ChildRuns
      def initialize(directory) = @directory = directory

      def latest(id, since:)
        Dir.glob(File.join(directory, "#{id}-*.jsonl"))
          .reject { |path| path.end_with?(".artifacts.jsonl", ".failures.jsonl") }
          .filter_map { |path| summarize(path) }.select { |run| run["started"] >= since }
          .max_by { |run| run["started"] }
      end

      private

      attr_reader :directory

      def summarize(path)
        rows = File.readlines(path).map { |line| JSON.parse(line) }
        start = rows.first
        return unless start && start["e"] == "run_start"
        run_details(rows, start: start).merge("stop" => stop_reason(path))
      end

      def run_details(rows, start:)
        published = rows.reverse.find { |event| event["e"] == "publish" }
        done = rows.reverse.find { |event| event["e"] == "done" }
        {"started" => Time.parse(start["ts"]), "last_ts" => Time.parse(rows.last["ts"]),
         "pr" => published&.dig("pr") || start["pr"], "sha" => (done || published)&.dig("candidate_sha"), "done" => !done.nil?}
      end

      def stop_reason(path)
        failures = path.sub(/\.jsonl\z/, ".failures.jsonl")
        return false unless File.exist?(failures)
        stop = File.readlines(failures).map { |line| JSON.parse(line) }.find { |row| row["e"] == "stop" }
        stop && stop["reason"]
      end
    end

    class GitHubPr
      def call(repo, number:)
        output, error, status = Open3.capture3("gh", "pr", "view", number.to_s, "--repo", repo, "--json", "state,mergeable,headRefOid,baseRefName")
        raise Program::ProgramError, "gh pr view #{number} failed: #{error}" unless status.success?
        JSON.parse(output)
      end
    end
  end
end
