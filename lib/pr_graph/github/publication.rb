# frozen_string_literal: true

require "uri"

module PrGraph
  module GitHub
    module PrInput
      def self.number!(value)
        number = Integer(value, exception: false)
        raise GitHubPrCi::AdapterError, "PR number is invalid" unless number&.positive?
        number
      end

      def self.repo!(value)
        raise GitHubPrCi::AdapterError, "repository must be owner/name" unless value.to_s.match?(PrCiContract::REPOSITORY_NAME)
      end

      def self.identity!(value, label:)
        raise GitHubPrCi::AdapterError, "#{label} is missing" unless value.is_a?(String) && !value.empty? && !value.match?(/[\r\n]/)
      end

      def self.body!(file)
        raise GitHubPrCi::AdapterError, "pull request body file is missing" unless File.file?(file.to_s)
      end

      def self.pull(target)
        raise ArgumentError, "expected :repo and :pr_number" unless target.keys.sort == %i[pr_number repo]
        repo!(target[:repo])
        Pull.new(target[:repo], number!(target[:pr_number]))
      end
    end

    class Publication
      Request = Data.define(:repo, :worktree, :base, :head, :title, :body_file, :pr_number, :draft)
      Selection = Data.define(:pull, :action)

      def initialize(transport, clock:, contract:)
        @transport, @clock, @contract = transport, clock, contract
      end

      def publish(request)
        publish_validated(request)
      rescue KeyError, JSON::ParserError => error
        fail!("malformed GitHub response: #{error.message}")
      end

      def publish_fields(**fields)
        publish(Request.new(**{pr_number: nil, draft: true}.merge(fields)))
      end

      def reconcile(pull)
        manifest(transport.get(pull.repository), pr: transport.get(pull.endpoint), action: "reconciled")
      rescue KeyError, JSON::ParserError => error
        fail!("malformed GitHub response: #{error.message}")
      end

      def reconcile_target(**target) = reconcile(PrInput.pull(target))

      private

      attr_reader :transport, :clock, :contract

      def publish_validated(request)
        validate_request!(request)
        candidate = head_sha(request.worktree)
        repository = transport.get("repos/#{request.repo}")
        selection = select(request)
        validate_result(manifest(repository, pr: selection.pull, action: selection.action), request: request, candidate: candidate)
      end

      def validate_request!(request)
        PrInput.repo!(request.repo)
        PrInput.identity!(request.base, label: "base ref")
        PrInput.identity!(request.head, label: "head ref")
        PrInput.identity!(request.title, label: "pull request title")
        PrInput.body!(request.body_file)
      end

      def head_sha(worktree)
        fail!("worktree is missing") unless File.directory?(worktree.to_s)
        candidate = transport.capture("git", "-C", File.expand_path(worktree), "rev-parse", "HEAD").strip
        fail!("worktree HEAD is not a full Git SHA") unless candidate.match?(EventLog::GIT_SHA)
        candidate
      end

      def select(request)
        return adopt(request, number: PrInput.number!(request.pr_number)) if request.pr_number
        matches = open_matches(request)
        fail!("ambiguous open pull requests for #{request.head}") if matches.length > 1
        return adopt(request, number: matches.first.fetch("number")) if matches.one?
        Selection.new(transport.get(Pull.new(request.repo, create(request)).endpoint), "created")
      end

      def adopt(request, number:) = Selection.new(transport.get(Pull.new(request.repo, number).endpoint), "adopted")

      def open_matches(request)
        query = URI.encode_www_form_component("#{request.repo.split('/', 2).first}:#{request.head}")
        pages = transport.pages("repos/#{request.repo}/pulls?state=open&head=#{query}&per_page=100")
        fail!("paginated GitHub response must be an array") unless pages.is_a?(Array)
        pages.flatten
      end

      def create(request)
        created = transport.capture(*create_argv(request)).strip
        number = Integer(created[%r{/pull/(\d+)(?:\z|[?#])}, 1], exception: false)
        fail!("could not identify the created pull request") unless number&.positive?
        number
      end

      def create_argv(request)
        flags = request.draft ? ["--draft"] : []
        ["gh", "pr", "create", "--repo", request.repo, *flags, "--base", request.base,
         "--head", request.head, "--title", request.title, "--body-file", File.expand_path(request.body_file)]
      end

      def validate_result(result, request:, candidate:)
        contract.validate_publish!(result, candidate_sha: candidate)
        pr = result.fetch("pull_request")
        fail!("pull request base does not match #{request.base}") unless pr["base_ref"] == request.base
        fail!("pull request head does not match #{request.head}") unless pr["head_ref"] == request.head
        result
      end

      def manifest(repository, pr:, action:)
        {"schema_version" => 1, "action" => action, "observed_at" => clock.call.utc.iso8601(6),
         "repository" => {"id" => repository.fetch("node_id"), "name_with_owner" => repository.fetch("full_name")},
         "pull_request" => pr_record(pr)}
      end

      def pr_record(pr)
        {"id" => pr.fetch("node_id"), "number" => pr.fetch("number"), "url" => pr.fetch("html_url"),
         "base_ref" => pr.dig("base", "ref") || fail!("pull request base ref is missing"),
         "head_ref" => pr.dig("head", "ref") || fail!("pull request head ref is missing"),
         "head_sha" => pr.dig("head", "sha") || fail!("pull request head SHA is missing"),
         "is_draft" => pr.fetch("draft"), "state" => pr.fetch("state"), "updated_at" => pr.fetch("updated_at")}
      end

      def fail!(message) = raise(GitHubPrCi::AdapterError, message)
    end
  end
end
