# frozen_string_literal: true

module PrGraph
  class Coordinator
    class RunPolicy
      include Component

      # An added node may run before there is a candidate or a worktree. Its lease names the worktree when it reads one,
      # and then its attempt may only close on the tree it opened on.
      ADDED_NODE_POLICY = {
        "inputs" => [{"family" => "build_manifest", "candidate" => "any"}],
        "outputs" => [{"family" => "verification", "candidate" => "current"}],
        "mutation_guard" => false, "wait_node" => false, "outcome_kind" => nil
      }.freeze

      def added_node_policy(node)
        ADDED_NODE_POLICY if node.is_a?(String) && node.match?(/\Aw-[a-z0-9-]{1,48}\z/)
      end

      def node_policy(node)
        runtime.policy.fetch("nodes")[node] || added_node_policy(node) || error!("unknown coordinator node #{node}")
      end

      def writer_node
        runtime.policy.fetch("writer_node")
      end

      def validate_identity!
        error!("execution log path must end in .jsonl") unless runtime.execution_path.end_with?(".jsonl")
        error!("invalid run identity") unless runtime.run_id.match?(EventLog::UUID)
        error!("invalid conversation identity") unless runtime.session.match?(EventLog::SESSION)
      end

      def validate_policy!
        validate_contract_versions!
        validate_graph!
        nodes.each { |node, rules| validate_node!(node, rules: rules) }
        nodes.each { |node, rules| validate_introduction!(node, successor: rules["introduced_before"]) }
        nodes.each { |node, rules| validate_retirement!(node) if rules["retired"] }
      end

      private

      def nodes = runtime.policy.fetch("nodes")

      def dependencies(node)
        runtime.event_log.contract.fetch("graph").fetch("dependencies").fetch(node)
      end

      def validate_contract_versions!
        policy = runtime.policy
        error!("coordinator_policy_version must be 1") unless policy["coordinator_policy_version"] == 1
        error!("coordinator policy execution version mismatch") unless policy["execution_contract_version"] == runtime.event_log.version
        error!("coordinator policy artifact version mismatch") unless policy["artifact_contract_version"] == runtime.artifact_log.version
      end

      def validate_graph!
        expected = runtime.event_log.contract.fetch("graph").fetch("nodes")
        error!("coordinator policy nodes do not match execution graph") unless nodes.keys.sort == expected.sort
        error!("writer node must be BUILD") unless writer_node == "BUILD"
      end

      def validate_node!(node, rules:)
        validate_rule_fields!(rules, node: node)
        artifacts = rules.fetch("inputs") + rules.fetch("outputs")
        artifacts.each { |artifact| validate_artifact_rule!(artifact, node: node, outputs: rules.fetch("outputs")) }
        kind = rules["outcome_kind"]
        error!("#{node} has invalid outcome kind #{kind}") if kind && EventLog::OUTCOME_NODE[kind] != node
      end

      def validate_rule_fields!(rules, node:)
        %w[inputs outputs mutation_guard wait_node outcome_kind].each do |field|
          error!("#{node} policy is missing #{field}") unless rules.key?(field)
        end
      end

      def validate_artifact_rule!(rule, node:, outputs:)
        family = runtime.artifact_log.contract.fetch("families")[rule["family"]]
        error!("#{node} policy names unknown artifact family #{rule['family']}") unless family
        error!("#{rule['family']} cannot belong to #{node}") if outputs.include?(rule) && !family.fetch("nodes").include?(node)
        error!("invalid candidate policy for #{node}") unless %w[any current head].include?(rule["candidate"])
      end

      def validate_introduction!(node, successor:)
        return unless successor

        error!("#{node} introduced_before names unknown node #{successor}") unless nodes.key?(successor)
        error!("#{successor} must depend on introduced node #{node}") unless dependencies(successor).include?(node)
        error!("introduced node #{node} cannot be the writer") if node == writer_node
      end

      def validate_retirement!(node)
        error!("retired node #{node} cannot be the writer") if node == writer_node
        dependents = nodes.keys.select { |other| dependencies(other).include?(node) }
        error!("retired node #{node} still gates #{dependents.join(', ')}") if dependents.any?
      end
    end
  end
end
