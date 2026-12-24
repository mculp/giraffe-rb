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
            return Output.json(rows.map { |row| pick(row) }, jq: flags[:jq]) if flags[:json]
            Output.lines(*rows.map { |row| row.values_at("status", "conclusion", "name", "headBranch", "databaseId", "createdAt").join("\t") })
          end

          def view
            sha, row = found
            return Output.json(pick(json_view.run(sha, row: row)), jq: flags[:jq]) if flags[:json]
            jobs = wanted(row["jobs"])
            flags.on?(:log) || flags.on?(:failed) ? log(jobs) : watch
          end

          # Exits 8 while a job is running, which is what makes the caller look again.
          def watch
            jobs = found.last["jobs"]
            text = jobs.map { |job| "#{job.values_at('conclusion', 'status').compact.first}\t#{job['name']}\t(ID #{job['id']})\n" }.join
            Output.new(text: text, status: jobs.all? { |job| job["conclusion"] } ? 0 : TextView::PENDING)
          end

          private

          attr_reader :state, :json_view, :flags

          def rows = json_view.runs
          def pick(row) = row.slice(*flags.all(:json).flat_map { |list| list.split(",") })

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
