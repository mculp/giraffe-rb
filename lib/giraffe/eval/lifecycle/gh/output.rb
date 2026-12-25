# frozen_string_literal: true

require "json"
require "open3"

module Giraffe
  module Eval
    module Lifecycle
      module Gh
        # What a command prints, and the status it exits with.
        Output = Data.define(:text, :status) do
          def self.lines(*lines) = new(text: lines.map { |line| "#{line}\n" }.join, status: 0)
          def self.json(data, jq: nil) = new(text: jq ? filter(data, jq: jq) : "#{JSON.generate(data)}\n", status: 0)

          # gh has jq built in. Here it is the machine's.
          def self.filter(data, jq:)
            out, err, done = Open3.capture3("jq", "-rc", jq, stdin_data: JSON.generate(data))
            done.success? ? out : raise(Refused, err.strip)
          rescue Errno::ENOENT
            raise Unsupported, "--jq, because this machine has no jq"
          end
        end
      end
    end
  end
end
