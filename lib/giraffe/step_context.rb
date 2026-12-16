# frozen_string_literal: true

require "json"
require_relative "errors"
require_relative "model"
require_relative "attempt_provenance"
require_relative "requirements"
require_relative "checks/sandi_status"

module Giraffe
  # What a step is handed: the attempt it is doing, the harness's services, and the helpers that read and write the
  # graph for that attempt. Nothing about the graph is kept here, and it is frozen so that nothing can be: a step run
  # again after a crash has to see what the crash left, and `put` checks exactly that.
  class StepContext
    attr_reader :run, :node, :attempt, :services

    def initialize(run, services, node, attempt)
      @run, @services, @node, @attempt = run, services, node, attempt
      freeze
    end

    def git = @services.git
    def checks = @services.checks
    def github = @services.github
    def feedback = @services.feedback
    def review_app = @services.review_app
    def ac_audit_contract = @services.ac_audit_contract
    def spec_audit_contract = @services.spec_audit_contract

    def runtime = @run.state.fetch("runtime")
    def checkpoint(key, value) = @run.checkpoint(key, value: value)
    # Keeps why this attempt passed or blocked, as a bounded list of requirements with met/unmet and a reason.
    def record_requirements(rows) = Requirements.record(@run, attempt: @attempt, rows: rows)
    def worktree = File.join(@run.directory, "worktree")
    def base_sha = runtime.fetch("base_sha") { git.resolve_commit(@run.config["repo"], ref: @run.config["base"]) }
    def clause_ids = state.dig("outcome_context", "clauses")
    def read_only_checks(commands = @run.config["checks"])
      results = git.read_only(worktree) { checks.run(worktree, commands: commands) }
      SandiStatus.record(@run, attempt: @attempt, reports: results.filter_map { |row| row["sandi"] })
      results
    end

    def artifact_record(family)
      records = state.fetch("artifacts").select { |row| row["family"] == family && row["status"] == "current" }
      raise Error, "expected one current #{family}" unless records.one?
      AttemptProvenance.record_read(@run, attempt: @attempt, record: records.first)
      records.first
    end

    def artifact(family) = evidence(artifact_record(family))

    # The latest evidence of a family that an earlier attempt left, current or since superseded.
    # With extra: true the family is evidence a customization declared, which is about one candidate: proof left for
    # another candidate is not returned, so it has to be gathered again.
    def previous_artifact(family, extra: false)
      record = state.fetch("artifacts").select { |row| row["family"] == family && row["attempt_id"] != @attempt }.max_by { |row| row["seq"] }
      return if record && extra && record["candidate_sha"] != current_candidate
      record && evidence(record)
    end

    def attempted_artifact(family)
      record = attempted_record(family)
      record && evidence(record)
    end

    # candidate: is the commit the evidence is about, perspective: whose view it is, and covered: the outcomes it covers.
    # extra: true marks evidence a customization declared; it must be about the current candidate.
    def put(family, content, extra: false, **claim)
      bind_to_candidate!(family, claim[:candidate]) if extra
      existing = attempted_record(family)
      return replayed(existing, content, claim[:candidate]) if existing
      @run.coordinator.put_artifact(metadata(family, **claim), content: JSON.generate(content))
    end

    def finish(pr: nil, candidate_sha: nil, **options)
      publication = PrGraph::Coordinator::Publication.new(pr: pr, candidate_sha: candidate_sha) if pr || candidate_sha
      completion = PrGraph::Coordinator::Completion.new(publication: publication, **options)
      @run.coordinator.complete(@node, attempt_id: @attempt, completion: completion)
    end

    # The wake this attempt waits on, made once: a step run again after a crash finds the one its attempt registered.
    # It is fired, so completing or failing the attempt leaves nothing live behind.
    def wake_id(kind)
      found = state.fetch("wakes").find { |_id, wake| wake["attempt_id"] == @attempt && wake["kind"] == kind }
      return found.first if found
      id = transition_wake(kind, state: "registered").fetch("wake_id")
      transition_wake(kind, state: "armed", wake_id: id)
      id
    end

    def fire_wake(id, kind)
      return unless %w[registered armed].include?(state.fetch("wakes").dig(id, "state"))
      transition_wake(kind, state: "armed", wake_id: id) if state.fetch("wakes").dig(id, "state") == "registered"
      transition_wake(kind, state: "fired", wake_id: id)
    end

    # What an outside effect has recorded, by key, in the run's state: intended before it is made, done after.
    def effect(key) = @run.state.fetch("runtime").fetch("effects", {})[key]
    def record_effect(key, record) = @run.checkpoint_entry("effects", key: key, value: record)

    # The scope says where and how the model may work: cwd: (default the worktree), writable: (default false) and
    # unit: (default "main").
    def ask(role, inputs, **scope, &accept)
      scope = {cwd: worktree, writable: false, unit: "main"}.merge(scope)
      request = Model::Request.new(role: role, attempt: @attempt, inputs: {"ticket" => @run.state["ticket"]}.merge(inputs), **scope)
      @services.model.call(request, &accept)
    end

    # What a step has no edit or evidence for is a person's to settle. The step stays open; the answer reaches its next call.
    def ask_a_person(id, text)
      @run.update(status: "waiting_for_answers", questions: [{"id" => id, "text" => text, "role" => @node.downcase, "attempt_id" => @attempt}])
      raise Parked, "waiting for a person's answer"
    end

    private

    def transition_wake(kind, state:, wake_id: nil)
      transition = PrGraph::Coordinator::WakeTransition.new(kind: kind, state: state, wake_id: wake_id)
      @run.coordinator.wake(@node, attempt_id: @attempt, transition: transition)
    end

    def state = @run.coordinator.snapshot

    def bind_to_candidate!(family, candidate)
      return if candidate == current_candidate
      raise Error, "#{family} is extra evidence for candidate #{candidate.inspect}, not the current candidate #{current_candidate.inspect}; gather it again"
    end

    def current_candidate
      state.fetch("artifacts").select { |row| row["family"] == "build_manifest" && row["status"] == "current" }.max_by { |row| row["seq"] }&.fetch("candidate_sha")
    end
    def evidence(record) = @services.outcome_contract.read_artifact!(record, artifact_path: @run.path)
    def attempted_record(family) = state["artifacts"].find { |row| row["family"] == family && row["attempt_id"] == @attempt }

    def metadata(family, **claim)
      claim = {candidate: nil, perspective: "author", covered: [], wake_id: nil}.merge(claim)
      {"family" => family, "node" => @node, "attempt_id" => @attempt, "producer" => "giraffe-harness",
       "input_sha" => claim[:candidate] || base_sha, "candidate_sha" => claim[:candidate], "content_type" => "application/json",
       "wake_id" => claim[:wake_id], "perspective" => claim[:perspective], "covered_outcomes" => claim[:covered]}
    end

    # Run again after a crash, a step finds what its attempt already put, and may put only the same.
    def replayed(existing, content, candidate)
      raise Error, "recovery would replace #{existing['family']} with different evidence" unless evidence(existing) == content && existing["candidate_sha"] == candidate
      existing
    end
  end
end
