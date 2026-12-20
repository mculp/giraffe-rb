# frozen_string_literal: true

# Journal and failure-queue readers for ToolNodeUnchangedShaTest.
module UnchangedShaAssertions
  private

  def journal_links(run)
    Dir[File.join(File.dirname(run.path), "*.jsonl")].flat_map { |f| File.readlines(f).filter_map { |l| JSON.parse(l) rescue nil } }
                                       .select { |e| e.is_a?(Hash) && e["e"] == "link" }
  end

  def assert_unique_findings(run)
    findings = run.coordinator.snapshot.fetch("failure_queue").fetch("findings")
    ids = findings.map { |f| [f["source_node"], f["source_attempt_id"], f["revision"]] }
    assert_equal ids.uniq, ids
  end

  def invalidation_reasons(run)
    failed = verifications(run).select { |a| a["node"] == "w-flaky" }.map { |a| a["artifact_id"] }
    links = journal_links(run).select { |l| l["relation"] == "invalidates" }
    links.select { |l| failed.include?(l["to_artifact_id"]) }.map { |l| l["reason"] }
  end
end
