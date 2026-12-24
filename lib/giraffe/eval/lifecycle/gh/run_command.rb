# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      module Gh
        # gh run: what CI did with each commit.
        class RunCommand
          VALUES = {"-R" => :repo, "--repo" => :repo, "-b" => :branch, "--branch" => :branch, "-L" => :count, "--limit" => :count, "-c" => :commit, "--commit" => :commit,
                    "-j" => :job, "--job" => :job, "--json" => :json, "-q" => :jq, "--jq" => :jq, "-i" => :interval, "--interval" => :interval,
                    "-w" => :workflow, "--workflow" => :workflow, "-s" => :status, "--status" => :status, "-e" => :event, "--event" => :event}.freeze
          SWITCHES = {"--log" => :log, "--log-failed" => :failed, "--exit-status" => :exit_status, "-v" => :verbose, "--verbose" => :verbose, "--failed" => :failed}.freeze

          def initialize(state, origin:)
            @state = state
            @json_view = JsonView.new(state, origin: origin)
          end

          def call(argv)
            action, *rest = argv
            raise Refused, "run #{rest.first} cannot be rerun: the workflow file does not allow it" if action == "rerun"
            raise Unsupported, "run #{action}" unless %w[list view watch].include?(action)
            @flags = Arguments.parse(rest, values: VALUES, switches: SWITCHES)
            public_send(action)
          end

          def list
            return Output.json(rows.map { |row| flags.pick(row) }, jq: flags[:jq]) if flags[:json]
            Output.lines(*rows.map { |row| row.values_at("status", "conclusion", "name", "headBranch", "databaseId", "createdAt").join("\t") })
          end

          def view
            sha, row = found
            return Output.json(flags.pick(json_view.runs.find { |run| run["headSha"] == sha }), jq: flags[:jq]) if flags[:json]
            jobs = wanted(row["jobs"])
            flags.on?(:log) || flags.on?(:failed) ? log(jobs) : Output.new(text: table(jobs), status: verdict(jobs))
          end

          # Exits 8 while a job is running, which is what makes the caller look again.
          def watch
            jobs = found.last["jobs"]
            Output.new(text: table(jobs), status: jobs.all? { |job| job["conclusion"] } ? verdict(jobs) : TextView::PENDING)
          end

          private

          attr_reader :state, :json_view, :flags

          def table(jobs) = jobs.map { |job| "#{job.values_at('conclusion', 'status').compact.first}\t#{job['name']}\t(ID #{job['id']})\n" }.join
          # Only --exit-status makes a failed run fail the command.
          def verdict(jobs) = flags.on?(:exit_status) && jobs.any? { |job| job["conclusion"] == "failure" } ? 1 : 0

          def rows
            runs = json_view.runs.select { |row| row["headSha"].start_with?(flags[:commit].to_s) }
            flags[:count] ? runs.first(flags[:count].to_i) : runs
          end

          def found
            wanted = flags.words.first || flags[:job].to_s[0..-2]
            state["commits"].find { |_sha, row| row["run"].to_s == wanted } || raise(Refused, "failed to get run: HTTP 404: Not Found")
          end

          def wanted(jobs)
            jobs = jobs.select { |job| job["id"].to_s == flags[:job] } if flags[:job]
            flags.on?(:failed) ? jobs.select { |job| job["conclusion"] == "failure" } : jobs
          end

          def log(jobs)
            raise Refused, "run is still in progress; logs will be available when it is complete" unless jobs.all? { |job| job["conclusion"] }
            Output.lines(*jobs.flat_map { |job| job["log"].lines.map { |line| "#{job['name']}\tRun #{job['name']}\t#{job['completed_at']} #{line.chomp}" } })
          end
        end
      end
    end
  end
end
