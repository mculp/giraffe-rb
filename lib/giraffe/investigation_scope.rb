# frozen_string_literal: true

module Giraffe
  # Scope can change only through explicit directives in an operator's INVESTIGATE answer.
  # Keep the directive and its attribution in the same state revision as the answer itself.
  class InvestigationScope
    CHOICE = /\Ascope choose (\S+) (\S+)\z/
    WAIVER = /\Ascope waive (\S+) -- (\S.*)\z/
    DIRECTIVE = /\Ascope (?:choose|waive)(?:\s|\z)/

    def initialize(run) = @run = run

    def attach(changes, ids:)
      answers = changes.fetch(:answers)
      updates = ids.filter_map { |id| attributed_answer(id, answer: answers.fetch(id)) }.to_h
      validate_unique!(updates)
      changes.merge(answers: answers.merge(updates))
    end

    def self.effective(run, attempt_id:)
      history = run.state.fetch("answers").values.flat_map { |answer| answer.fetch("scope_rulings", []) }
      for_attempt = history.select { |ruling| ruling["attempt_id"] == attempt_id }
      for_attempt.group_by { |ruling| ruling["clause_id"] }.values.map { |rows| rows.max_by { |row| row["answer_revision"] } }
                 .sort_by { |row| row["clause_id"] }
    end

    private

    attr_reader :run

    def attributed_answer(id, answer:)
      directives = answer.fetch("answer").to_s.lines.map(&:strip).grep(DIRECTIVE)
      return if directives.empty?
      question = run.state.fetch("questions").find { |row| row["id"] == id }
      attribution = attribution_for(question)
      [id, answer.merge("scope_rulings" => directives.map { |line| ruling(line).merge(attribution) })]
    end

    def attribution_for(question)
      raise Error, "scope directives require an open INVESTIGATE question" unless investigate_question?(question)
      {"question_id" => question["id"], "attempt_id" => question["attempt_id"], "answer_revision" => run.state.fetch("revision") + 1}
    end

    def investigate_question?(question)
      return false unless question&.dig("role") == "investigate"
      snapshot.dig("attempts", question["attempt_id"])&.values_at("node", "state") == %w[INVESTIGATE open]
    end

    def ruling(line)
      if (match = line.match(CHOICE)) then return choose(match[1], option: match[2]) end
      if (match = line.match(WAIVER)) then return waive(match[1], reason: match[2]) end
      raise Error, "use scope choose CLAUSE OPTION or scope waive CLAUSE -- REASON on its own line"
    end

    def choose(id, option:)
      alternatives = clause!(id).fetch("alternatives", [])
      raise Error, "unknown alternative #{option} for clause #{id}" unless alternatives.any? { |row| row["id"] == option }
      {"action" => "choose", "clause_id" => id, "alternative_id" => option}
    end

    def waive(id, reason:)
      clause!(id)
      {"action" => "waive", "clause_id" => id, "reason" => reason}
    end

    def clause!(id)
      clauses.find { |row| row["id"] == id } || raise(Error, "unknown scope clause #{id}")
    end

    def clauses
      @clauses ||= begin
        register = PrGraph::OutcomeContract.new.read_artifact!(current_triage, artifact_path: run.path).fetch("outcome_register")
        register.fetch("positive_postconditions") + register.fetch("negative_face")
      end
    end

    def snapshot = @snapshot ||= run.coordinator.snapshot

    def current_triage
      rows = snapshot.fetch("artifacts").select { |row| row.values_at("family", "status") == %w[triage_brief current] }
      raise Error, "scope directives need one current TRIAGE brief" unless rows.one?
      rows.first
    end

    def validate_unique!(updates)
      ids = updates.values.flat_map { |answer| answer.fetch("scope_rulings").map { |ruling| ruling["clause_id"] } }
      raise Error, "one scope directive per clause is allowed in each answer submission" unless ids.uniq == ids
    end
  end
end
