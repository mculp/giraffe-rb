# frozen_string_literal: true

require "open3"

module Giraffe
  module Eval
    module Lifecycle
      module Gh
        # The repository that was pushed to.
        class Origin
          def initialize(path)
            @path = path
          end

          # The commit a branch is at, or nil when it was never pushed.
          def head(branch) = branch && git("rev-parse", "--verify", "--quiet", "refs/heads/#{branch}")&.strip
          def branches = git("for-each-ref", "--format=%(refname:short)", "refs/heads").lines.map(&:strip)
          def diff(base, head:) = git("diff", "#{base}...#{head}").to_s

          def files(base, head:)
            git("diff", "--name-status", "--no-renames", "#{base}...#{head}").to_s.lines.map do |line|
              status, name = line.chomp.split("\t", 2)
              {"filename" => name, "status" => {"A" => "added", "D" => "removed"}.fetch(status, "modified")}
            end
          end

          def commits(base, head:)
            git("log", "--reverse", "--format=%H%x09%s", "#{base}..#{head}").to_s.lines.map do |line|
              sha, subject = line.chomp.split("\t", 2)
              {"sha" => sha, "commit" => {"message" => subject}}
            end
          end

          def exists?(path, at:) = !git("cat-file", "-e", "#{at}:#{path}").nil?
          def lines(path, at:) = git("show", "#{at}:#{path}").to_s.lines.map(&:chomp)

          private

          attr_reader :path

          def git(*args)
            out, _err, status = Open3.capture3("git", "-C", path, *args)
            out if status.success?
          end
        end
      end
    end
  end
end
