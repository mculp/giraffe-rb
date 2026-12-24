# frozen_string_literal: true

require "uri"

module Giraffe
  module Eval
    module Lifecycle
      module Gh
        # gh api: one REST or GraphQL call.
        class ApiCommand
          VALUES = {"-X" => :verb, "--method" => :verb, "-H" => :header, "--header" => :header, "-f" => :raw, "--raw-field" => :raw,
                    "-F" => :typed, "--field" => :typed, "--input" => :input, "-q" => :jq, "--jq" => :jq, "--cache" => :cache, "--hostname" => :host}.freeze
          SWITCHES = {"--paginate" => :paginate, "--slurp" => :slurp, "--silent" => :silent}.freeze
          LITERALS = {"true" => true, "false" => false, "null" => nil}.freeze

          def initialize(state, origin:)
            @state, @origin = state, origin
          end

          def call(argv)
            flags = Arguments.parse(argv, values: VALUES, switches: SWITCHES)
            answer = answer(flags, fields: fields(flags))
            answer = [answer] if flags.on?(:slurp)
            flags.on?(:silent) ? Output.lines : Output.json(answer, jq: flags[:jq])
          end

          private

          attr_reader :state, :origin

          def answer(flags, fields:)
            endpoint = flags.words.first.to_s.delete_prefix("/")
            return GraphQL.new(state, origin: origin).call(fields.delete("query").to_s, variables: fields) if endpoint == "graphql"
            rest(endpoint, verb: flags[:verb], fields: fields)
          end

          # As in gh, a call with fields is a POST unless it says otherwise.
          def rest(endpoint, verb:, fields:)
            return AUTHOR if endpoint == "user"
            path, query = endpoint.split("?", 2)
            asked = URI.decode_www_form(query.to_s).to_h
            method = verb ? verb.upcase : default_verb(fields)
            Routes.new(state, origin: origin, fields: asked.merge(fields)).call(method, path: local(path))
          end

          def default_verb(fields) = fields.empty? ? "GET" : "POST"

          # The path inside this repository. There is no other one to ask about.
          def local(path)
            inside = path.match(%r{\Arepos/([^/]+/[^/]+)/?(.*)\z}) or raise Unsupported, "the endpoint #{path}"
            raise Refused, "Not Found (HTTP 404)" unless ["{owner}/{repo}", ":owner/:repo", state["repo"].downcase].include?(inside[1].downcase)
            inside[2]
          end

          def fields(flags)
            raw = flags.all(:raw).to_h { |pair| pair.split("=", 2) }
            typed = flags.all(:typed).to_h { |pair| pair.split("=", 2) }.transform_values { |value| typed(value) }
            body(flags).merge(raw, typed)
          end

          def body(flags)
            flags.on?(:input) ? JSON.parse(flags.text(:none, file: :input)) : {}
          end

          def typed(value)
            return File.read(value.delete_prefix("@"), encoding: Encoding::UTF_8) if value.start_with?("@") && value != "@-"
            return $stdin.read if value == "@-"
            LITERALS.fetch(value) { value.match?(/\A-?\d+\z/) ? value.to_i : value }
          end
        end
      end
    end
  end
end
