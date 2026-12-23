# frozen_string_literal: true

require "json"
require_relative "errors"
require_relative "command"
require_relative "git"
require_relative "model"
require_relative "attempt_provenance"
require_relative "requirements"
require_relative "checks/sandi_status"
require_relative "config/repo_location"

module Giraffe
  # What a step is handed: the attempt it is doing, the harness's services, and the helpers that read and write the
  # graph for that attempt. Nothing about the graph is kept here, and it is frozen so that nothing can be: a step run
  # again after a crash has to see what the crash left, and `put` checks exactly that.
  class StepContext
    attr_reader :run, :node, :attempt, :services

    def initialize(run:, services:, node:, attempt:)
      @run, @services, @node, @attempt = run, services, node, attempt
      freeze
    end

    def git = services.git
    def checks = services.checks
    def github = services.github
    def feedback = services.feedback
    def review_app = services.review_app
    def ac_audit_contract = services.ac_audit_contract
    def spec_audit_contract = services.spec_audit_contract

    def runtime = run.state.fetch("runtime")
    def checkpoint(key, value:) = run.checkpoint(key, value: value)
    def record_requirements(rows) = Requirements.record(run, attempt: attempt, rows: rows)
    def worktree = File.join(run.directory, "worktree")
    def workdir = Config::RepoLocation.workdir(run.config, worktree: worktree)
    # Asked before WORKTREE has saved it, so a stacked parent's commit may still have to be fetched.
    def base_sha = runtime.fetch("base_sha") { Git::Checkouts::BaseResolver.for_run(git: git, config: run.config) }
    def clause_ids = state.dig("outcome_context", "clauses")

    def read_only_checks(commands = run.config["checks"]) = recorded_checks { checks.run(workdir, commands: commands) }

    # The block's check results, once it is known to have left the candidate alone.
    def recorded_checks(&)
      git.read_only(worktree, &).tap { |results| SandiStatus.record(run, attempt: attempt, reports: results.filter_map { |row| row["sandi"] }) }
    end

    def artifact_record(family)
      records = state.fetch("artifacts").select { |row| row["family"] == family && row["status"] == "current" }
      raise Error, "expected one current #{family}" unless records.one?
      AttemptProvenance.record_read(run, attempt: attempt, record: records.first)
      records.first
    end

    def artifact(family) = evidence(artifact_record(family))

    def previous_artifact(family, extra: false)
      record = state.fetch("artifacts").select { |row| row["family"] == family && row["attempt_id"] != attempt }.max_by { |row| row["seq"] }
      return if record && extra && record["candidate_sha"] != current_candidate
      record && evidence(record)
    end

    def attempted_artifact(family) = attempted_record(family)&.then { |record| evidence(record) }

    def put(family, content:, extra: false, **claim)
      bind_to_candidate!(family, candidate: claim[:candidate]) if extra
      existing = attempted_record(family)
      return replayed(existing, content: content, candidate: claim[:candidate]) if existing
      run.coordinator.put_artifact(metadata(family, **claim), content: JSON.generate(content))
    end

    def finish(pr: nil, candidate_sha: nil, **options)
      publication = PrGraph::Coordinator::Publication.new(pr: pr, candidate_sha: candidate_sha) if pr || candidate_sha
      completion = PrGraph::Coordinator::Completion.new(publication: publication, **options)
      run.coordinator.complete(node, attempt_id: attempt, completion: completion)
    end

    def wake_id(kind)
      found = state.fetch("wakes").find { |_id, wake| wake["attempt_id"] == attempt && wake["kind"] == kind }
      return found.first if found
      id = transition_wake(kind, state: "registered").fetch("wake_id")
      transition_wake(kind, state: "armed", wake_id: id)
      id
    end

    def fire_wake(id, kind:)
      return unless %w[registered armed].include?(state.fetch("wakes").dig(id, "state"))
      transition_wake(kind, state: "armed", wake_id: id) if state.fetch("wakes").dig(id, "state") == "registered"
      transition_wake(kind, state: "fired", wake_id: id)
    end

    def effect(key) = run.state.fetch("runtime").fetch("effects", {})[key]
    def record_effect(key, record:) = run.checkpoint_entry("effects", key: key, value: record)

    def ask(role, inputs:, **scope, &accept)
      refuse, again = scope.delete(:refuse_questions), scope.delete(:retry_refused) != false
      services.model.call(request_for(role, inputs: inputs, **scope), refuse_questions: refuse, retry_refused: again, &accept)
    end

    # Runs the block with this ask already under way. Asking the same thing inside it takes the answer.
    def alongside(role, inputs:, &) = services.model.alongside(request_for(role, inputs: inputs), &)

    # Paid calls made by the latest ask.
    def paid_calls = services.model.paid_calls

    def ask_a_person(id, text:)
      question = {"id" => id, "text" => text, "role" => node.downcase, "attempt_id" => attempt}
      run.update(status: "waiting_for_answers", questions: [question], runtime: services.model.park_runtime)
      raise Parked, "waiting for a person's answer"
    end

    private

    def request_for(role, inputs:, **scope) = Model::Request.new(role: role, attempt: attempt, inputs: {"ticket" => run.state["ticket"]}.merge(inputs), **{cwd: workdir, writable: false, unit: "main"}.merge(scope))

    def transition_wake(kind, state:, wake_id: nil)
      transition = PrGraph::Coordinator::WakeTransition.new(kind: kind, state: state, wake_id: wake_id)
      run.coordinator.wake(node, attempt_id: attempt, transition: transition)
    end

    def state = run.coordinator.snapshot

    def bind_to_candidate!(family, candidate:)
      return if candidate == current_candidate
      raise Error, "#{family} is extra evidence for candidate #{candidate.inspect}, not the current candidate #{current_candidate.inspect}; gather it again"
    end

    def current_candidate
      state.fetch("artifacts").select { |row| row["family"] == "build_manifest" && row["status"] == "current" }.max_by { |row| row["seq"] }&.fetch("candidate_sha")
    end

    def evidence(record) = services.outcome_contract.read_artifact!(record, artifact_path: run.path)
    def attempted_record(family) = state["artifacts"].find { |row| row["family"] == family && row["attempt_id"] == attempt }

    def metadata(family, **claim)
      claim = {candidate: nil, perspective: "author", covered: [], wake_id: nil}.merge(claim)
      input_sha = claim[:candidate].then { |sha| sha ? sha : base_sha }
      {"family" => family, "node" => node, "attempt_id" => attempt, "producer" => "giraffe-harness",
       "input_sha" => input_sha, "candidate_sha" => claim[:candidate], "content_type" => "application/json",
       "wake_id" => claim[:wake_id], "perspective" => claim[:perspective], "covered_outcomes" => claim[:covered]}
    end

    def replayed(existing, content:, candidate:)
      raise Error, "recovery would replace #{existing['family']} with different evidence" unless evidence(existing) == content && existing["candidate_sha"] == candidate
      existing
    end
  end
end
