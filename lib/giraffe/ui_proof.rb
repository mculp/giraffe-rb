# frozen_string_literal: true

require_relative "git/evidence"

module Giraffe
  # Publishes browser screenshots captured at VERIFY on a dedicated evidence branch and renders markdown that
  # embeds them in the pull request description, without changing the candidate head.
  module UiProof
    def self.render(context, verification, repo:)
      shots = Array(verification["screenshots"])
      return "" if shots.empty?
      candidate = verification.fetch("candidate_sha")
      branch = branch_name(context, candidate)
      publish(context, shots, branch, candidate) && markdown(shots, repo, branch)
    end

    def self.with_evidence(context, repo, proof: nil)
      parts = [render(context, context.artifact("verification"), repo: repo), proof]
      text = parts.compact.reject(&:empty?).join("\n\n")
      text.empty? ? nil : text
    end

    def self.branch_name(context, candidate) = "giraffe-evidence-#{context.run.id[0, 12]}-#{candidate[0, 12]}"

    def self.publish(context, shots, branch, candidate)
      files = shots.to_h { |shot| [shot.fetch("name"), shot.fetch("path")] }
      Git::Evidence.new(context.git, context.run.config["repo"], branch: branch)
                  .publish(files: files, message: "Giraffe UI proof for #{candidate}")
    end

    def self.markdown(shots, repo, branch)
      header = ["## UI proof", "", "Browser-tested at VERIFY on this candidate.", ""]
      (header + shots.flat_map { |shot| shot_lines(shot.fetch("name"), repo, branch) }).join("\n").strip
    end

    def self.shot_lines(name, repo, branch)
      url = "https://raw.githubusercontent.com/#{repo}/#{branch}/screenshots/#{name}"
      ["### #{name}", "", "![#{name}](#{url})", ""]
    end
  end
end
