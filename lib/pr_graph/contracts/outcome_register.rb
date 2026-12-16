# frozen_string_literal: true

module PrGraph
  module Contracts
    class OutcomeRegister
      def initialize(register, rules:, language:, checks:)
        @register = register
        @rules = rules
        @language = language
        @checks = checks
      end

      def projection(version:)
        validate!
        {"outcome_contract_version" => version, "actor_ids" => ids(actors),
         "clause_ids" => ids(clauses), "declared_gap_ids" => ids(gaps)}
      end

      private

      attr_reader :register, :rules, :language, :checks

      def actors = register["actors"]
      def clauses = register["positive_postconditions"] + register["negative_face"]
      def gaps = register["declared_gaps"]
      def ids(rows) = rows.map { |row| row.fetch("id") }

      def validate!
        validate_fields!
        actors.each_with_index { |actor, index| validate_actor!(actor, label: "actor #{index + 1}") }
        clauses.each { |clause| validate_clause!(clause) }
        gaps.each { |gap| validate_gap!(gap) }
        validate_register_identity!
      end

      def validate_fields!
        checks.exact_fields!(register, fields: rules.fetch("required_fields"), label: "outcome_register")
        checks.text!(register["why"], label: "outcome_register.why")
        %w[actors positive_postconditions negative_face].each { |field| checks.populated_array!(register[field], label: "outcome_register.#{field}") }
        checks.array!(gaps, label: "outcome_register.declared_gaps")
      end

      def validate_register_identity!
        language.mechanism_free!(register["why"], label: "outcome_register.why")
        duplicates = checks.duplicates(ids(actors + clauses + gaps))
        checks.fail!("outcome register contains duplicate id(s): #{duplicates.join(', ')}") if duplicates.any?
      end

      def validate_actor!(actor, label:)
        checks.exact_fields!(actor, fields: rules.fetch("actor_fields"), label: label)
        language.id!(actor["id"], label: "#{label} id")
        language.mechanism_free!(actor["situation"], label: "actor #{actor['id']} situation")
      end

      def validate_gap!(gap)
        checks.exact_fields!(gap, fields: rules.fetch("gap_fields"), label: "declared gap")
        language.id!(gap["id"], label: "declared gap id")
        language.mechanism_free!(gap["reason"], label: "declared gap #{gap['id']}")
      end

      def validate_clause!(clause)
        checks.exact_fields!(clause, fields: clause_fields(clause), label: "outcome clause")
        language.id!(clause["id"], label: "outcome clause id")
        language.mechanism_free!(clause["statement"], label: "outcome clause #{clause['id']}")
        validate_alternatives!(clause) if clause.key?("alternatives")
      end

      def clause_fields(clause)
        fields = rules.fetch("clause_fields")
        clause.is_a?(Hash) && clause.key?("alternatives") ? fields + ["alternatives"] : fields
      end

      def validate_alternatives!(clause)
        alternatives = checks.array!(clause["alternatives"], label: "outcome clause alternatives")
        ids = alternatives.map { |option| alternative_id!(option) }
        checks.fail!("outcome clause #{clause['id']} requires at least two distinct alternatives") if ids.size < 2 || ids.uniq != ids
      end

      def alternative_id!(option)
        checks.exact_fields!(option, fields: %w[id statement], label: "outcome alternative")
        language.id!(option["id"], label: "outcome alternative id")
        language.mechanism_free!(option["statement"], label: "outcome alternative #{option['id']}")
        option["id"]
      end
    end
  end
end
