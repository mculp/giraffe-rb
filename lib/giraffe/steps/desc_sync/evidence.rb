# frozen_string_literal: true

module Giraffe
  module Steps
    class DescSync < PostPublication
      # Uploads browser screenshots to a separate evidence branch and embeds them in the managed PR summary.
      module Evidence
        START = "<!-- giraffe:evidence:start -->"
        FINISH = "<!-- giraffe:evidence:end -->"

        private

        def evidence_section
          shots = evidence_shots
          return "" if shots.empty?
          files = evidence_files(shots)
          evidence_markdown(files, upload_evidence(files))
        end

        def evidence_shots
          context.artifact("verification").fetch("screenshots", []).select do |shot|
            shot["path"].is_a?(String) && File.file?(shot["path"])
          end
        end

        def evidence_files(shots)
          shots.each_with_index.to_h do |shot, index|
            name = evidence_name(shot["name"], index)
            [shot["path"], {"name" => name, "path" => "screenshots/#{candidate[0, 7]}/#{name}"}]
          end
        end

        def evidence_name(name, index)
          base = File.basename(name.to_s).gsub(/[^A-Za-z0-9._-]+/, "-")
          base.empty? || %w[. ..].include?(base) ? "screenshot-#{index + 1}.png" : base
        end

        def upload_evidence(files)
          payload = files.to_h { |source, row| [row["path"], source] }
          context.git.evidence_branch(context.run.config["repo"], branch: "giraffe-evidence/#{context.run.id}",
                                      files: payload, message: "UI proof for #{candidate}")
        rescue StandardError
          nil
        end

        def evidence_markdown(files, commit)
          lines = [START, "## UI verification", ""]
          files.sort.each { |source, row| lines << evidence_line(row, source, commit) }
          lines << FINISH
          lines.join("\n")
        end

        def evidence_line(row, source, commit)
          url = commit && "https://raw.githubusercontent.com/#{context.run.config['github_repo']}/#{commit}/#{row['path']}"
          label = PrGraph::ContentScan.redact(row["name"]).to_s
          return "- `#{label}`: screenshot upload unavailable" unless url
          "![#{label}](#{url})"
        end

        def apply_evidence(body, proof)
          return body if proof.empty?
          cleaned = strip_evidence(body)
          return "#{cleaned.rstrip}\n\n#{proof}" unless cleaned.include?(PullRequestSummary::FINISH)
          cleaned.sub(PullRequestSummary::FINISH) { "#{proof}\n#{PullRequestSummary::FINISH}" }
        end

        def strip_evidence(body)
          body.to_s.gsub(/\n*#{Regexp.escape(START)}.*?#{Regexp.escape(FINISH)}\n*/m, "\n")
        end
      end
    end
  end
end
