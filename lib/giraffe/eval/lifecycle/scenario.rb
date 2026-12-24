# frozen_string_literal: true

require "json"
require_relative "../../errors"

module Giraffe
  module Eval
    module Lifecycle
      ROOT = File.expand_path("../../../../evals/lifecycle", __dir__)

      # One ticket for the sample shop, and what goes wrong once its pull request is open. Nothing here but the ticket is
      # shown to the arm.
      Scenario = Data.define(:id, :directory, :data) do
        def self.all(root: ROOT)
          Dir[File.join(root, "scenarios", "*", "scenario.json")].sort.map { |path| read(path) }
        end

        def self.read(path)
          new(id: File.basename(File.dirname(path)), directory: File.dirname(path), data: JSON.parse(File.read(path, encoding: Encoding::UTF_8)))
        rescue JSON::ParserError => e
          raise Error, "cannot read #{path}: #{e.message}"
        end

        def self.select(ids, root: ROOT)
          found = all(root: root)
          return found if ids.nil? || ids == ["all"]
          unknown = ids - found.map(&:id)
          raise Error, "unknown scenario(s): #{unknown.join(', ')}. There are: #{found.map(&:id).join(', ')}" if unknown.any?
          found.select { |scenario| ids.include?(scenario.id) }
        end

        def ticket = data.fetch("ticket")
        def ui? = data["ui"] == true
        def jobs = data.fetch("ci")
        def scope = data.fetch("scope")
        # The rules of the review bot that ask for something the ticket rules out.
        def wrong_findings = data.fetch("wrong_findings", [])
        def draft_fails = data.fetch("draft_fails", [])
        def description = {"says" => [], "never_says" => []}.merge(data.fetch("description", {}))
        # The title and description that a person would publish one of the steps with.
        def pull_request(step)
          words = data.fetch("pull_request", {}).fetch(File.basename(step), {})
          title = words.fetch("title", ticket.fetch("title"))
          {"title" => title, "body" => "## Description\n\n#{words.fetch('body', "#{title}.")}"}
        end

        def path(*names) = File.join(directory, *names)
        def held(*names) = File.expand_path(File.join("../..", *names), directory)
        def shop = held("shop")
        def browser_files = Dir[path("browser", "*.json")].sort

        # The commits a trial that makes the expected mistakes would push, as directories of files to write.
        def steps = %w[draft solution].map { |name| path(name) }.select { |directory| File.directory?(directory) }
      end
    end
  end
end
