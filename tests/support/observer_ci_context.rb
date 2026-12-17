# frozen_string_literal: true

class ObserverCiContext
  CANDIDATE = "a" * 40
  PULL_REQUEST = {"repository" => {"id" => "repo-1", "name_with_owner" => "example/app"},
                  "pull_request" => {"id" => "pr-1", "number" => 7, "state" => "open", "head_sha" => CANDIDATE, "base_ref" => "main", "head_ref" => "candidate"}}.freeze

  Coordinator = Data.define(:partials) do
    def partial(node, attempt_id:, note:) = partials << [node, attempt_id, note]
  end

  Run = Data.define(:coordinator) do
    def check_cancelled! = nil
    def state = {"runtime" => {}}
    def config = {}
  end

  class GitHub
    def initialize = @calls = 0

    def reconcile_pr(repo:, pr_number:) = PULL_REQUEST

    def reconcile_ci(wake_id:, **)
      @calls = calls + 1
      overall = calls == 1 ? "pending" : "passed"
      {"overall" => overall, "wake_id" => wake_id, "authoritative_run_ids" => %w[r1 r2],
       "checks" => [{"run_id" => "r1", "state" => "passed"}, {"run_id" => "r2", "state" => overall}]}
    end

    private

    attr_reader :calls
  end

  attr_reader :run, :github, :checkpoints, :result

  def initialize
    @run = Run.new(Coordinator.new([]))
    @github = GitHub.new
    @checkpoints = []
  end

  def node = "CI-WATCH"
  def attempt = "att-ci-1"
  def checkpoint(key, value:) = checkpoints << [key, value]
  def artifact(_family) = PULL_REQUEST
  def artifact_record(_family) = {"candidate_sha" => CANDIDATE}
  def attempted_artifact(_family) = nil
  def wake_id(_kind) = "wake-1"
  def fire_wake(_wake, kind:) = nil
  def clause_ids = []
  def finish = nil
  def put(_family, content:, **) = @result = content
end
