# frozen_string_literal: true

require "json"
require "time"

module Giraffe
  module Eval
    module Lifecycle
      module Gh
        AUTHOR = {"login" => "shop-dev", "node_id" => "U_shopdev", "id" => 42, "type" => "User"}.freeze
        BOT = {"login" => "review-bot[bot]", "node_id" => "BOT_reviewbot", "id" => 41, "type" => "Bot"}.freeze

        # The simulated pull request, in one JSON file that the bench and every gh call share. +commits+ holds what CI
        # said about each commit, in the order the commits were pushed.
        class State
          EMPTY = {"pull" => nil, "commits" => {}, "threads" => [], "reviews" => [], "comments" => [], "calls" => [], "unsupported" => [], "serial" => 0}.freeze

          def self.create(path, repo:, origin:)
            File.write(path, JSON.generate(EMPTY.merge("repo" => repo, "origin" => origin)))
            new(path)
          end

          # A number that no other object of this pull request has, as GitHub's ids are.
          def self.serial(state) = state["serial"] += 1
          def self.now = Time.now.utc.iso8601

          def initialize(path)
            @path = path
          end

          def read = locked(File::LOCK_SH) { |file| JSON.parse(file.read) }

          # Yields the state to change, saves it, and returns what the block returned.
          def update
            locked(File::LOCK_EX) do |file|
              state = JSON.parse(file.read)
              yield(state).tap { save(file, state: state) }
            end
          end

          private

          attr_reader :path

          def locked(mode)
            File.open(path, "r+", encoding: Encoding::UTF_8) do |file|
              file.flock(mode)
              yield(file)
            end
          end

          def save(file, state:)
            file.rewind
            file.write(JSON.generate(state))
            file.flush
            file.truncate(file.pos)
          end
        end
      end
    end
  end
end
