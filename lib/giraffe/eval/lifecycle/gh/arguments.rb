# frozen_string_literal: true

module Giraffe
  module Eval
    module Lifecycle
      module Gh
        # gh's flags, which can come before or after the words of a command.
        class Arguments
          # +values+ maps each flag that takes a value to its name, and +switches+ each one that does not.
          def self.parse(argv, values: {}, switches: {})
            new(values: values, switches: switches).parse(argv)
          end

          attr_reader :words

          def initialize(values:, switches:)
            @values, @switches = values, switches
            @words, @given = [], Hash.new { |all, name| all[name] = [] }
          end

          def parse(argv)
            rest = argv.flat_map { |word| split(word) }
            take(rest) until rest.empty?
            self
          end

          def [](name) = given.key?(name) ? given[name].last : nil
          def all(name) = given.key?(name) ? given[name] : []
          def on?(name) = given.key?(name)

          # The text of a flag, or of the file another flag names. "-" is what was piped in.
          def text(name, file:)
            return self[name] unless on?(file)
            self[file] == "-" ? $stdin.read : File.read(self[file], encoding: Encoding::UTF_8)
          end

          # The fields that --json names, as gh gives them or refuses them.
          def pick(row)
            names = all(:json).flat_map { |list| list.split(",") }
            unknown = names - row.keys
            raise Refused, "Unknown JSON field: \"#{unknown.first}\"\nAvailable fields:\n  #{row.keys.sort.join("\n  ")}" if unknown.any?
            row.slice(*names)
          end

          private

          attr_reader :values, :switches, :given

          def split(word)
            flag, value = word.split("=", 2)
            value && values.key?(flag) && flag.start_with?("--") ? [flag, value] : [word]
          end

          def take(rest)
            word = rest.shift
            return given[values[word]] << rest.shift.to_s if values.key?(word)
            return given[switches[word]] << true if switches.key?(word)
            raise Unsupported, "unknown flag: #{word}" if word.match?(/\A-\D/)
            words << word
          end
        end
      end
    end
  end
end
