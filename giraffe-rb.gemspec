# frozen_string_literal: true

require_relative "lib/giraffe/version"

Gem::Specification.new do |spec|
  # "giraffe" on RubyGems is another project (2010). Everything inside is Giraffe, so taking that name over is this
  # one line.
  spec.name = "giraffe-rb"
  spec.version = Giraffe::VERSION
  spec.authors = ["Matt Culpepper"]
  spec.summary = "Takes a change from a Linear ticket to a reviewed draft PR"
  spec.description = "A Ruby harness that runs every required step as code and calls a model only for judgment or " \
                     "for writing code, each call with a fresh context, a fixed tool list and a validated output schema."
  spec.homepage = "https://github.com/mculp/giraffe-rb"
  spec.required_ruby_version = ">= 3.3"
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["rubygems_mfa_required"] = "true"

  # The library reads its prompts, schemas and contracts from beside lib/, and requires parts of scripts/.
  spec.executables = %w[giraffe giraffe-auspecs-selector]
  spec.files = Dir["lib/**/*.rb", "scripts/*.rb", "prompts/*.md", "schemas/*.json", "references/*", *spec.executables.map { |name| "bin/#{name}" },
                   "README.md", "docs/*.md", "docs/orca-*.png", "docs/giraffe-local.json", "scripts/orca_preview.mjs",
                   "plugins/giraffe/orca-plugin.json", "plugins/giraffe/worker.mjs", "plugins/giraffe/bridge.mjs",
                   "plugins/giraffe/panel/*.{html,css,mjs}"]
  spec.bindir = "bin"

  spec.add_dependency "json_schemer", "~> 2.5"

  # The SQLite backend loads sqlite3 only when chosen (docs/running.md).
end
