# frozen_string_literal: true

module PrGraph
  class Coordinator
    class ContentGate
      include Component

      def validate_content_contract!(node, outputs:, state:, review:)
        return validate_delivery!(node, outputs: outputs, review: review) if %w[PUBLISH CI-WATCH BOT-FEEDBACK].include?(node)

        validate_local!(node, outputs: outputs, state: state, review: review)
      end

      private

      def validate_local!(node, outputs:, state:, review:)
        case node
        when "TRIAGE" then runtime.outcome_contract.validate_register!(content(outputs, family: "triage_brief"))
        when "REPRODUCE" then validate_reproduction!(outputs, state: state)
        else validate_plan_or_verify!(node, outputs: outputs, state: state, review: review)
        end
      end

      def validate_plan_or_verify!(node, outputs:, state:, review:)
        return validate_plan!(outputs, state: state) if node == "PLAN"
        return unless node == "VERIFY" && review.pass

        runtime.verification_gate.validate_verification(content(outputs, family: "verification"), state: state, worktree: review.worktree)
      end

      def validate_delivery!(node, outputs:, review:)
        case node
        when "PUBLISH" then validate_publish!(outputs)
        when "CI-WATCH" then validate_ci!(outputs, review: review)
        when "BOT-FEEDBACK" then validate_feedback!(outputs, review: review)
        end
      end

      def validate_reproduction!(outputs, state:)
        triage = runtime.artifact_index.current_artifacts(state, family: "triage_brief").first
        error!("REPRODUCE requires exactly one current triage_brief") unless triage
        repro = runtime.artifact_index.output_by_family!(outputs, family: "repro_report")
        register = runtime.outcome_contract.validate_register!(runtime.artifact_index.read_structured_artifact!(triage))
        runtime.repro_contract.validate_report!(runtime.artifact_index.read_structured_artifact!(repro), clause_ids: register.fetch("clause_ids"), input_sha: repro.fetch("input_sha"))
      end

      def validate_plan!(outputs, state:)
        implementation = content(outputs, family: "implementation_plan")
        tests = content(outputs, family: "test_plan")
        runtime.plan_gate.validate_plan(implementation, test_plan: tests, state: state)
      end

      def validate_publish!(outputs)
        publish = runtime.artifact_index.output_by_family!(outputs, family: "publish_manifest")
        runtime.pr_ci_contract.validate_publish!(runtime.artifact_index.read_structured_artifact!(publish), artifact: publish)
      end

      def validate_ci!(outputs, review:)
        ci = runtime.artifact_index.output_by_family!(outputs, family: "ci_result")
        runtime.pr_ci_contract.validate_ci!(runtime.artifact_index.read_structured_artifact!(ci), artifact: ci, expected_pass: review.pass)
      end

      def validate_feedback!(outputs, review:)
        feedback = runtime.artifact_index.output_by_family!(outputs, family: "bot_feedback")
        runtime.feedback_contract.validate!(runtime.artifact_index.read_structured_artifact!(feedback), artifact: feedback, expected_pass: review.pass)
      end

      def content(outputs, family:)
        artifact = runtime.artifact_index.output_by_family!(outputs, family: family)
        runtime.artifact_index.read_structured_artifact!(artifact)
      end
    end
  end
end
