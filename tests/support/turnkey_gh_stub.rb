# frozen_string_literal: true

require "rbconfig"

# Generates a real executable `gh` stub script on PATH backed by a real local bare origin repo.
# First pushed SHA fails CI with a log excerpt; subsequent pushed SHAs pass CI cleanly.
module TurnkeyGhStub
  SCRIPT = <<~'RUBY'
    # frozen_string_literal: true
    require "json"
    require "open3"

    STATE_FILE = ENV.fetch("GIRAFFE_E2E_GH_STATE")
    ORIGIN = ENV.fetch("GIRAFFE_E2E_ORIGIN")
    REPO = ENV.fetch("GIRAFFE_E2E_REPO")

    def load_state
      File.exist?(STATE_FILE) ? JSON.parse(File.read(STATE_FILE)) : {"pr" => nil, "first_sha" => nil}
    end

    def save_state(state)
      File.write(STATE_FILE, JSON.generate(state))
    end

    def flag_value(name)
      idx = ARGV.index(name)
      idx ? ARGV[idx + 1] : nil
    end

    def origin_sha(branch)
      out, _err, st = Open3.capture3("git", "-C", ORIGIN, "rev-parse", "refs/heads/#{branch}")
      raise "branch #{branch} not pushed to origin" unless st.success?
      out.strip
    end

    def pr_payload(state)
      pr = state.fetch("pr")
      sha = origin_sha(pr.fetch("head"))
      {"node_id" => "PR_7", "number" => 7, "html_url" => "https://github.com/#{REPO}/pull/7",
       "base" => {"ref" => pr.fetch("base")}, "head" => {"ref" => pr.fetch("head"), "sha" => sha},
       "draft" => true, "state" => "open", "body" => pr["body"].to_s, "updated_at" => "2026-01-01T00:00:00Z"}
    end

    def check_run_for(state, sha)
      state["first_sha"] ||= sha
      save_state(state)
      failed = (sha == state["first_sha"])
      {"id" => failed ? 901 : 902, "name" => "ci/unit", "status" => "completed",
       "conclusion" => failed ? "failure" : "success", "head_sha" => sha,
       "started_at" => "2026-01-01T00:00:01Z", "completed_at" => "2026-01-01T00:00:05Z",
       "details_url" => "https://github.com/#{REPO}/actions/runs/#{failed ? 55501 : 55502}/job/1"}
    end

    state = load_state
    case ARGV[0]
    when "pr"
      body = flag_value("--body-file")&.then { |f| File.read(f) }
      if ARGV[1] == "create"
        state["pr"] = {"base" => flag_value("--base"), "head" => flag_value("--head"), "title" => flag_value("--title"), "body" => body}
        save_state(state)
        puts "https://github.com/#{REPO}/pull/7"
      elsif ARGV[1] == "edit" && state["pr"]
        state["pr"]["body"] = body if body
        save_state(state)
      end
    when "run"
      puts "FAIL ci/unit: missing CI_REPAIR_MARKER in lib/greeter.rb"
    when "api"
      if ARGV.include?("graphql")
        puts JSON.generate([{"data" => {"repository" => {"pullRequest" => {"reviewThreads" => {"nodes" => []}}}}}])
      else
        endpoint = ARGV.last
        case endpoint
        when "repos/#{REPO}"
          puts JSON.generate("node_id" => "R_1", "full_name" => REPO)
        when %r{\Arepos/#{Regexp.escape(REPO)}/pulls\?}
          puts JSON.generate(state["pr"] ? [[pr_payload(state)]] : [[]])
        when "repos/#{REPO}/pulls/7"
          puts JSON.generate(pr_payload(state))
        when %r{\Arepos/#{Regexp.escape(REPO)}/commits/([0-9a-f]+)/check-runs}
          puts JSON.generate([{"check_runs" => [check_run_for(state, Regexp.last_match(1))]}])
        when %r{/statuses\?}, %r{/comments}, %r{/reviews}
          puts JSON.generate([[]])
        else
          abort "unhandled gh api endpoint: #{endpoint}"
        end
      end
    else
      exit 0
    end
  RUBY

  def self.install(bin_dir)
    path = File.join(bin_dir, "gh")
    File.write(path, "#!#{RbConfig.ruby}\n#{SCRIPT}")
    File.chmod(0o755, path)
    path
  end
end
