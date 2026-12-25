# frozen_string_literal: true

require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../../errors"

module Giraffe
  module Eval
    module Lifecycle
      # What a Giraffe trial has as its review_app_command. The shop needs no deployment: its page is in the candidate's
      # checkout, and its own browser check opens it. It runs the repository's scenarios for a deployment, and the plan's when
      # Giraffe asks for those.
      class ReviewApp
        CHECK = [RbConfig.ruby, "bin/browser-check", "--json"].freeze
        PAGE = "web/index.html"
        KINDS = %w[see no type click].freeze

        def initialize(env)
          @env = env
        end

        # The object that Giraffe reads.
        def call
          return check unless env["GIRAFFE_ACTION"] == "scenarios"
          planned = JSON.parse(env.fetch("GIRAFFE_SCENARIOS"))
          rows = Dir.mktmpdir { |directory| check(*planned.map { |scenario| save(scenario, directory: directory) }) }.fetch("scenarios")
          {"scenarios" => planned.zip(rows).map { |scenario, row| {"id" => scenario["id"], **row.slice("status", "reason")} }}
        end

        private

        attr_reader :env

        def check(*paths)
          out, status = Open3.capture2(*CHECK, *paths)
          status.success? ? JSON.parse(out) : raise(Error, "the browser check broke")
        end

        def save(scenario, directory:)
          id, name, steps = scenario.values_at("id", "name", "steps")
          opening, *rest = steps.map { |text| step(text, id: id) }
          raise Error, "#{id} has to start with {\"open\": \"#{PAGE}\", \"width\": 375}" unless opening["open"] == PAGE && opening["width"].is_a?(Integer)
          File.join(directory, "#{id}.json").tap { |path| File.write(path, JSON.generate("name" => name, "width" => opening["width"], "steps" => rest)) }
        end

        # A step nobody can do is a fault in the plan. Reported as a failure, it would send BUILD after code that is right.
        def step(text, id:)
          step = JSON.parse(text)
          return step if step.is_a?(Hash) && step.keys.intersect?(["open", *KINDS])
          raise Error, "#{id} has a step that browser/README.md does not list: #{text}"
        rescue JSON::ParserError
          raise Error, "#{id} has a step that is not JSON: #{text}"
        end
      end
    end
  end
end
